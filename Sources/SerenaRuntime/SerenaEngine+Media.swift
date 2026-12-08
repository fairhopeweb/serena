import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRef
import SerenaRender
import SerenaText

internal struct SubtreeCollectContext {
  var inheritedClip: LayoutRect
  var inheritedOffset: SIMD2<Float>
  var inheritedOpacity: Float
  var hiddenByDisplayNone: Bool
  var isVisuallyHidden: Bool
  var allowsHitTesting: Bool

  static func root(clip: LayoutRect) -> Self {
    Self(
      inheritedClip: clip,
      inheritedOffset: .zero,
      inheritedOpacity: 1.0,
      hiddenByDisplayNone: false,
      isVisuallyHidden: false,
      allowsHitTesting: true
    )
  }

  func resolve(for node: NodeDescriptor, absRect: LayoutRect) -> (
    hitRect: LayoutRect,
    emitHit: Bool,
    childContext: Self
  ) {
    let isDisplayNone = hiddenByDisplayNone || node.style.display == .none
    let ownOffset = node.visual.combinedOffset
    let rawOffset = inheritedOffset + ownOffset
    let effectiveOffset = SIMD2<Float>(
      rawOffset.x.isFinite ? rawOffset.x : 0,
      rawOffset.y.isFinite ? rawOffset.y : 0
    )
    let effectiveHidden = isVisuallyHidden || node.visual.isVisuallyHidden
    let effectiveAllowsHit = allowsHitTesting && node.visual.allowsHitTesting
    let baseOpacity: Float =
      node.visual.opacity.isFinite ? min(max(node.visual.opacity, 0.0), 1.0) : 1.0
    let liveOpacity: Float =
      node.visual.liveOpacity.map { live in
        let v = live.value
        return v.isFinite ? min(max(v, 0.0), 1.0) : 1.0
      } ?? 1.0
    let effectiveOpacity = inheritedOpacity * min(max(baseOpacity * liveOpacity, 0.0), 1.0)
    let hx = absRect.x + effectiveOffset.x
    let hy = absRect.y + effectiveOffset.y
    let hitRect = LayoutRect(
      x: hx.isFinite ? hx : absRect.x,
      y: hy.isFinite ? hy : absRect.y,
      width: absRect.width,
      height: absRect.height
    )
    let emitHit =
      !isDisplayNone && !effectiveHidden && effectiveAllowsHit
      && (effectiveOpacity > 0.001 || node.visual.contentShapeRect)
    let childClip: LayoutRect
    if isDisplayNone {
      childClip = .zero
    } else if node.visual.clipToBounds || node.scrollEnabled {
      childClip = AppSession.intersectRect(inheritedClip, hitRect)
    } else {
      childClip = inheritedClip
    }
    let next = Self(
      inheritedClip: childClip,
      inheritedOffset: effectiveOffset,
      inheritedOpacity: effectiveOpacity,
      hiddenByDisplayNone: isDisplayNone,
      isVisuallyHidden: effectiveHidden,
      allowsHitTesting: effectiveAllowsHit
    )
    return (hitRect, emitHit, next)
  }
}

extension AppSession {
  internal static let maxImageDimension = 8_192

  internal func stageNodeImage(
    _ image: NodeImage,
    payloadIndex: Int,
    into builder: inout CommitBuilderState
  ) -> ResolvedNodeImage? {
    guard Self.isValidImageFramebuffer(image.framebuffer) else {
      return nil
    }
    let w = image.framebuffer.width
    let h = image.framebuffer.height
    let (pixels, pOverflow) = w.multipliedReportingOverflow(by: h)
    let (imageBytes, bOverflow) = pixels.multipliedReportingOverflow(by: 4)
    let fitsAtlas =
      !pOverflow && !bOverflow && imageBytes <= imageAtlasMaxBytes
      && w + 2 <= imageAtlasPageSize && h + 2 <= imageAtlasPageSize

    var allocation: ImageAtlasAllocation?
    if fitsAtlas {
      var atlas =
        imageAtlas.take()
        ?? ImageAtlas(
          pageWidth: imageAtlasPageSize,
          pageHeight: imageAtlasPageSize,
          maxBytes: imageAtlasMaxBytes
        )
      allocation = atlas.insert(key: image.key, framebuffer: image.framebuffer)
      imageAtlas = consume atlas
    }

    builder.imageRecords.append(
      CommitImageRecord(payloadIndex: payloadIndex, image: image, allocation: allocation)
    )
    guard let allocation else {
      return nil
    }
    return ResolvedNodeImage(
      pageIndex: allocation.pageIndex,
      uvRect: allocation.uvRect,
      atlasOriginX: allocation.x,
      atlasOriginY: allocation.y,
      imageWidth: allocation.width,
      imageHeight: allocation.height,
      contentMode: image.contentMode,
      tint: image.tint,
      nearest: image.nearest
    )
  }

  internal func finalizeCommitImages(in builder: inout CommitBuilderState) -> [RGBA8Framebuffer]? {
    var atlas = imageAtlas.take()
    let hasAtlasContent: Bool
    let basePageCount: Int
    if let unwrapped = atlas.take() {
      hasAtlasContent = unwrapped.entryCount > 0 || hasUploadedImageAtlas
      basePageCount = hasAtlasContent ? unwrapped.pageCount : 0
      atlas = consume unwrapped
    } else {
      hasAtlasContent = false
      basePageCount = 0
    }

    let (standalonePages, standaloneKeys) = resolveStandaloneImages(
      records: builder.imageRecords,
      atlas: &atlas,
      basePageCount: basePageCount,
      nodes: &builder.nodes
    )

    let atlasDirty: Bool
    let atlasPages: [RGBA8Framebuffer]
    if var unwrapped = atlas.take() {
      let dirtyRects = unwrapped.consumeDirtyRects()
      let currentGeneration = unwrapped.generation
      let currentPageCount = unwrapped.pageCount
      atlasDirty =
        hasAtlasContent
        && (!dirtyRects.isEmpty
          || currentGeneration != lastImageAtlasGeneration
          || currentPageCount != lastImageAtlasPageCount
          || !hasUploadedImageAtlas)
      if hasAtlasContent {
        atlasPages = unwrapped.pages
        lastImageAtlasGeneration = currentGeneration
        lastImageAtlasPageCount = currentPageCount
        hasUploadedImageAtlas = true
      } else {
        atlasPages = []
      }
      imageAtlas = consume unwrapped
    } else {
      atlasDirty = false
      atlasPages = []
    }

    let standaloneChanged = standaloneKeys != lastStandaloneImageKeys
    guard atlasDirty || standaloneChanged else {
      return nil
    }
    lastStandaloneImageKeys = standaloneKeys
    return atlasPages + standalonePages
  }

  private func resolveStandaloneImages(
    records: [CommitImageRecord],
    atlas: inout ImageAtlas?,
    basePageCount: Int,
    nodes: inout [PresentedNodePayload]
  ) -> (pages: [RGBA8Framebuffer], keys: [ImageKey]) {
    var standalonePages: [RGBA8Framebuffer] = []
    var standaloneKeys: [ImageKey] = []
    var standaloneIndexByKey: [ImageKey: Int] = [:]

    for record in records {
      let isLiveInAtlas: Bool
      if let expected = record.allocation, var unwrapped = atlas.take() {
        if let live = unwrapped.lookup(key: record.image.key) {
          isLiveInAtlas =
            live.pageIndex == expected.pageIndex
            && live.x == expected.x
            && live.y == expected.y
            && live.generation == expected.generation
        } else {
          isLiveInAtlas = false
        }
        atlas = consume unwrapped
      } else {
        isLiveInAtlas = false
      }
      if isLiveInAtlas {
        continue
      }

      let standalonePageIndex: Int
      if let existing = standaloneIndexByKey[record.image.key] {
        standalonePageIndex = existing
      } else {
        standalonePageIndex = basePageCount + standalonePages.count
        standaloneIndexByKey[record.image.key] = standalonePageIndex
        standalonePages.append(record.image.framebuffer)
        standaloneKeys.append(record.image.key)
      }
      nodes[record.payloadIndex].resolvedImage = ResolvedNodeImage(
        pageIndex: standalonePageIndex,
        uvRect: SIMD4(0.0, 0.0, 1.0, 1.0),
        atlasOriginX: 0,
        atlasOriginY: 0,
        imageWidth: record.image.framebuffer.width,
        imageHeight: record.image.framebuffer.height,
        contentMode: record.image.contentMode,
        tint: record.image.tint,
        nearest: record.image.nearest
      )
    }
    return (standalonePages, standaloneKeys)
  }

  private static func isValidImageFramebuffer(_ fb: RGBA8Framebuffer) -> Bool {
    let w = fb.width
    let h = fb.height
    guard w > 0 && h > 0 && w <= Self.maxImageDimension && h <= Self.maxImageDimension else {
      return false
    }
    let (pixels, pOverflow) = w.multipliedReportingOverflow(by: h)
    let (expectedBytes, bOverflow) = pixels.multipliedReportingOverflow(by: 4)
    return !pOverflow && !bOverflow && fb.bytes.count >= expectedBytes
  }

  internal func emitLocalTextInstances(
    for node: NodeDescriptor,
    rect: LayoutRect,
    scale: Float
  ) -> [GPUInstance] {
    guard let (text, textStyle) = node.text, !text.isEmpty,
      rect.width > 0 && rect.height > 0
    else {
      return []
    }
    let horizontalInset =
      Self.finiteNonNegative(node.style.padding.leading)
      + Self.finiteNonNegative(node.style.padding.trailing)
      + Self.finiteNonNegative(node.style.border.leading)
      + Self.finiteNonNegative(node.style.border.trailing)
    let contentWidth = max(0, rect.width - horizontalInset)
    let wrapWidth: Float = contentWidth > 0 ? (contentWidth + 0.01) : 0.0
    if node.textSpans.isEmpty {
      return textSystem.emitInstances(
        text: text,
        style: textStyle,
        origin: .zero,
        maxWidth: wrapWidth,
        mode: glyphRenderMode,
        clip: GPUInstance.noClip,
        deviceScale: scale
      )
    }
    return textSystem.emitInstances(
      text: text,
      spans: node.textSpans,
      style: textStyle,
      origin: .zero,
      maxWidth: wrapWidth,
      mode: glyphRenderMode,
      clip: GPUInstance.noClip,
      deviceScale: scale
    )
  }

  internal nonisolated static func finiteNonNegative(_ value: Float) -> Float {
    value.isFinite ? max(value, 0) : 0
  }

  internal nonisolated static func intersectRect(_ a: LayoutRect, _ b: LayoutRect) -> LayoutRect {
    guard a.x.isFinite && a.y.isFinite && a.width.isFinite && a.height.isFinite,
      b.x.isFinite && b.y.isFinite && b.width.isFinite && b.height.isFinite
    else {
      return .zero
    }
    let x0 = max(a.x, b.x)
    let y0 = max(a.y, b.y)
    let x1 = min(a.x + a.width, b.x + b.width)
    let y1 = min(a.y + a.height, b.y + b.height)
    if !(x1 > x0) || !(y1 > y0) {
      return LayoutRect(x: x0, y: y0, width: 0, height: 0)
    }
    return LayoutRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }
}
