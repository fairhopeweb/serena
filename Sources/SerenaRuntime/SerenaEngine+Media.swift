import SerenaCore
import SerenaGPU
import SerenaImage
import SerenaLayout
import SerenaRef
import SerenaRender
import SerenaText

extension AppSession {
  internal static let maxImageDimension = 8_192
  private static let colorGlyphImageDomainHi: UInt64 = 0x434F_4C52_474C_5950

  internal func stageCanvasPrimitivesMedia(
    _ primitives: [CanvasPrimitive],
    payloadIndex: Int,
    isClipShape: Bool,
    scale: Float,
    into builder: inout CommitBuilderState
  ) -> (
    stripped: [CanvasPrimitive],
    texts: [Int: [GPUInstance]],
    images: [Int: ResolvedNodeImage]
  ) {
    guard !primitives.isEmpty else {
      return ([], [:], [:])
    }
    var stripped = primitives
    var texts: [Int: [GPUInstance]] = [:]
    var images: [Int: ResolvedNodeImage] = [:]
    for idx in primitives.indices {
      switch primitives[idx] {
      case .text(let string, let style, let origin, let maxWidth):
        if let emitted = stageCanvasTextPrimitive(
          string: string, style: style, origin: origin, maxWidth: maxWidth,
          primitiveIndex: idx, payloadIndex: payloadIndex,
          isClipShape: isClipShape, scale: scale, into: &builder
        ) {
          texts[idx] = emitted
        }
      case .image(let nodeImage, let rect):
        let target: CommitImageTarget =
          isClipShape ? .clipShapePrimitive(index: idx) : .canvasPrimitive(index: idx)
        if rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite,
          rect.width > 0.0 && rect.height > 0.0,
          let resolved = stageNodeImage(
            nodeImage, payloadIndex: payloadIndex, target: target, into: &builder)
        {
          images[idx] = resolved
        }
        let lightweight = NodeImage(
          key: nodeImage.key,
          framebuffer: RGBA8Framebuffer(width: 0, height: 0),
          contentMode: nodeImage.contentMode,
          tint: nodeImage.tint,
          nearest: nodeImage.nearest
        )
        stripped[idx] = .image(lightweight, rect: rect)
      case .rect, .circle, .capsule, .line, .triangle:
        break
      }
    }
    return (stripped, texts, images)
  }

  private func stageCanvasTextPrimitive(
    string: String, style: TextStyle, origin: SIMD2<Float>, maxWidth: Float?,
    primitiveIndex: Int, payloadIndex: Int, isClipShape: Bool, scale: Float,
    into builder: inout CommitBuilderState
  ) -> [GPUInstance]? {
    guard !string.isEmpty, origin.x.isFinite && origin.y.isFinite else { return nil }
    let wrapWidth: Float?
    if let mw = maxWidth {
      guard mw.isFinite && mw > 0.0 else { return nil }
      wrapWidth = mw + 0.01
    } else {
      wrapWidth = nil
    }
    var staged: [(image: NodeImage, allocation: ImageAtlasAllocation?)] = []
    let emitted = textSystem.emitInstances(
      text: string, style: style, origin: .zero, maxWidth: wrapWidth,
      mode: glyphRenderMode, clip: GPUInstance.noClip, deviceScale: scale,
      colorGlyphSink: { placement in
        guard let item = self.stageColorGlyphInAtlas(placement) else { return nil }
        staged.append((item.image, item.allocation))
        return item.instance
      }
    )
    if !staged.isEmpty {
      _ = recordStagedColorGlyphs(
        instances: emitted, staged: staged, payloadIndex: payloadIndex,
        makeTarget: { instIdx in
          isClipShape
            ? .clipShapeTextColorGlyph(primitiveIndex: primitiveIndex, instanceIndex: instIdx)
            : .canvasTextColorGlyph(primitiveIndex: primitiveIndex, instanceIndex: instIdx)
        },
        into: &builder
      )
    }
    return emitted.isEmpty ? nil : emitted
  }

  internal func stageNodeImage(
    _ image: NodeImage,
    payloadIndex: Int,
    target: CommitImageTarget = .nodeBackground,
    into builder: inout CommitBuilderState
  ) -> ResolvedNodeImage? {
    guard Self.isValidImageFramebuffer(image.framebuffer) else {
      return nil
    }
    let allocation = allocateInImageAtlas(image)
    builder.imageRecords.append(
      CommitImageRecord(
        payloadIndex: payloadIndex, target: target, image: image, allocation: allocation)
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

  private func allocateInImageAtlas(_ image: NodeImage) -> ImageAtlasAllocation? {
    let w = image.framebuffer.width
    let h = image.framebuffer.height
    let (pixels, pOverflow) = w.multipliedReportingOverflow(by: h)
    let (imageBytes, bOverflow) = pixels.multipliedReportingOverflow(by: 4)
    let fitsAtlas =
      !pOverflow && !bOverflow && imageBytes <= imageAtlasMaxBytes
      && w + 2 <= imageAtlasPageSize && h + 2 <= imageAtlasPageSize
    guard fitsAtlas else { return nil }
    var atlas =
      imageAtlas.take()
      ?? ImageAtlas(
        pageWidth: imageAtlasPageSize,
        pageHeight: imageAtlasPageSize,
        maxBytes: imageAtlasMaxBytes
      )
    let allocation = atlas.insert(key: image.key, framebuffer: image.framebuffer)
    imageAtlas = consume atlas
    return allocation
  }

  internal func stageColorGlyphInAtlas(
    _ placement: ColorGlyphQuadPlacement
  ) -> (image: NodeImage, allocation: ImageAtlasAllocation?, instance: GPUInstance)? {
    let fb = placement.bitmap.framebuffer
    guard Self.isValidImageFramebuffer(fb) else { return nil }
    let key = ImageKey(
      lo: placement.bitmap.cacheKey,
      hi: Self.colorGlyphImageDomainHi,
      targetWidth: fb.width,
      targetHeight: fb.height
    )
    let nodeImage = NodeImage(
      key: key,
      framebuffer: fb,
      contentMode: .stretch,
      tint: nil,
      nearest: false
    )
    let allocation = allocateInImageAtlas(nodeImage)
    let pageIndex = allocation?.pageIndex ?? 0
    let uv =
      allocation.map {
        SIMD4<Float>(Float($0.x), Float($0.y), Float($0.width), Float($0.height))
      } ?? SIMD4<Float>(0.0, 0.0, Float(fb.width), Float(fb.height))
    let inst = GPUInstance.image(
      rect: placement.rect,
      uv: uv,
      pageIndex: pageIndex,
      radii: .zero,
      opacity: 1.0,
      tint: nil,
      nearest: false,
      premultiplied: false,
      clip: placement.clip
    )
    return (nodeImage, allocation, inst)
  }

  internal func recordStagedColorGlyphs(
    instances: [GPUInstance],
    staged: [(image: NodeImage, allocation: ImageAtlasAllocation?)],
    payloadIndex: Int,
    makeTarget: (Int) -> CommitImageTarget,
    into builder: inout CommitBuilderState
  ) -> [CachedColorGlyph] {
    let imageKind = PrimitiveKind.image.shaderValue
    var cached: [CachedColorGlyph] = []
    cached.reserveCapacity(staged.count)
    var stagedIdx = 0
    for instIdx in instances.indices where instances[instIdx].params.y == imageKind {
      guard stagedIdx < staged.count else { break }
      let item = staged[stagedIdx]
      stagedIdx += 1
      builder.imageRecords.append(
        CommitImageRecord(
          payloadIndex: payloadIndex,
          target: makeTarget(instIdx),
          image: item.image,
          allocation: item.allocation
        )
      )
      cached.append(CachedColorGlyph(instanceIndex: instIdx, image: item.image))
    }
    return cached
  }

  private func currentImageAtlasState() -> (generation: UInt64, evictionCount: Int) {
    guard let atlas = imageAtlas.take() else { return (0, 0) }
    let state = (atlas.generation, atlas.evictionCount)
    imageAtlas = consume atlas
    return state
  }
}

extension AppSession {
  internal func finalizeCommitImages(
    in builder: inout CommitBuilderState,
    forceFullSnapshot: Bool = false
  ) -> [RGBA8Framebuffer]? {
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
    guard forceFullSnapshot || atlasDirty || standaloneChanged else {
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
      if isRecordLiveInAtlas(record, atlas: &atlas) {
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
      patchStandaloneTarget(
        record, standalonePageIndex: standalonePageIndex, nodes: &nodes
      )
    }
    return (standalonePages, standaloneKeys)
  }

  private func isRecordLiveInAtlas(
    _ record: CommitImageRecord,
    atlas: inout ImageAtlas?
  ) -> Bool {
    guard let expected = record.allocation, var unwrapped = atlas.take() else { return false }
    let isLive: Bool
    if let live = unwrapped.lookup(key: record.image.key) {
      isLive =
        live.pageIndex == expected.pageIndex
        && live.x == expected.x
        && live.y == expected.y
        && live.generation == expected.generation
    } else {
      isLive = false
    }
    atlas = consume unwrapped
    return isLive
  }

  private func patchStandaloneTarget(
    _ record: CommitImageRecord,
    standalonePageIndex: Int,
    nodes: inout [PresentedNodePayload]
  ) {
    let fb = record.image.framebuffer
    let fullTexelUV = SIMD4<Float>(0.0, 0.0, Float(fb.width), Float(fb.height))
    let resolved = ResolvedNodeImage(
      pageIndex: standalonePageIndex,
      uvRect: SIMD4(0.0, 0.0, 1.0, 1.0),
      atlasOriginX: 0,
      atlasOriginY: 0,
      imageWidth: fb.width,
      imageHeight: fb.height,
      contentMode: record.image.contentMode,
      tint: record.image.tint,
      nearest: record.image.nearest
    )
    switch record.target {
    case .nodeBackground:
      nodes[record.payloadIndex].resolvedImage = resolved
    case .canvasPrimitive(let primIndex):
      nodes[record.payloadIndex].canvasResolvedImages[primIndex] = resolved
    case .clipShapePrimitive(let primIndex):
      nodes[record.payloadIndex].clipShapeResolvedImages[primIndex] = resolved
    case .textColorGlyph(let instIndex):
      if instIndex < nodes[record.payloadIndex].textInstances.count {
        nodes[record.payloadIndex].textInstances[instIndex].params.x = Float(standalonePageIndex)
        nodes[record.payloadIndex].textInstances[instIndex].uv = fullTexelUV
      }
    case .canvasTextColorGlyph(let primIndex, let instIndex):
      if var list = nodes[record.payloadIndex].canvasTextInstances[primIndex],
        instIndex < list.count
      {
        list[instIndex].params.x = Float(standalonePageIndex)
        list[instIndex].uv = fullTexelUV
        nodes[record.payloadIndex].canvasTextInstances[primIndex] = list
      }
    case .clipShapeTextColorGlyph(let primIndex, let instIndex):
      if var list = nodes[record.payloadIndex].clipShapeTextInstances[primIndex],
        instIndex < list.count
      {
        list[instIndex].params.x = Float(standalonePageIndex)
        list[instIndex].uv = fullTexelUV
        nodes[record.payloadIndex].clipShapeTextInstances[primIndex] = list
      }
    case .textTransitionStaticColorGlyph(let idx):
      Self.patchTransitionGlyph(
        &nodes[record.payloadIndex].textTransition, list: \.staticInstances,
        index: idx, page: standalonePageIndex, uv: fullTexelUV)
    case .textTransitionOutgoingColorGlyph(let idx):
      Self.patchTransitionGlyph(
        &nodes[record.payloadIndex].textTransition, list: \.outgoingInstances,
        index: idx, page: standalonePageIndex, uv: fullTexelUV)
    case .textTransitionIncomingColorGlyph(let idx):
      Self.patchTransitionGlyph(
        &nodes[record.payloadIndex].textTransition, list: \.incomingInstances,
        index: idx, page: standalonePageIndex, uv: fullTexelUV)
    }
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
    scale: Float,
    payloadIndex: Int,
    into builder: inout CommitBuilderState
  ) -> [GPUInstance] {
    guard let (text, textStyle) = node.text else {
      emittedTextCacheByNodeID.removeValue(forKey: node.id)
      return []
    }
    guard !text.isEmpty, rect.width > 0 && rect.height > 0 else {
      return []
    }
    let horizontalInset =
      Self.finiteNonNegative(node.style.padding.leading)
      + Self.finiteNonNegative(node.style.padding.trailing)
      + Self.finiteNonNegative(node.style.border.leading)
      + Self.finiteNonNegative(node.style.border.trailing)
    let contentWidth = max(0, rect.width - horizontalInset)
    let wrapWidth: Float = contentWidth > 0 ? (contentWidth + 0.01) : 0.0
    let imgStateStart = currentImageAtlasState()
    let lookupKey = makeEmittedTextCacheKey(
      text: text, style: textStyle, spans: node.textSpans,
      wrapWidth: wrapWidth, scale: scale, imgState: imgStateStart
    )
    if let cached = emittedTextCacheByNodeID[node.id], cached.key == lookupKey {
      return rebindCachedTextInstances(cached, payloadIndex: payloadIndex, into: &builder)
    }
    let startEvictions = textSystem.atlas.evictionCount
    var staged: [(image: NodeImage, allocation: ImageAtlasAllocation?)] = []
    let emitted = textSystem.emitInstances(
      text: text,
      spans: node.textSpans,
      style: textStyle,
      origin: .zero,
      maxWidth: wrapWidth,
      mode: glyphRenderMode,
      clip: GPUInstance.noClip,
      deviceScale: scale,
      colorGlyphSink: { placement in
        guard let item = self.stageColorGlyphInAtlas(placement) else { return nil }
        staged.append((item.image, item.allocation))
        return item.instance
      }
    )
    let cachedColorGlyphs =
      staged.isEmpty
      ? []
      : recordStagedColorGlyphs(
        instances: emitted,
        staged: staged,
        payloadIndex: payloadIndex,
        makeTarget: { .textColorGlyph(instanceIndex: $0) },
        into: &builder
      )
    let imgStateEnd = currentImageAtlasState()
    if textSystem.atlas.evictionCount == startEvictions
      && imgStateEnd.evictionCount == imgStateStart.evictionCount
    {
      let storedKey = makeEmittedTextCacheKey(
        text: text, style: textStyle, spans: node.textSpans,
        wrapWidth: wrapWidth, scale: scale, imgState: imgStateEnd
      )
      emittedTextCacheByNodeID[node.id] = EmittedTextCacheEntry(
        key: storedKey, instances: emitted, colorGlyphs: cachedColorGlyphs
      )
    } else {
      emittedTextCacheByNodeID.removeValue(forKey: node.id)
    }
    return emitted
  }

  private func makeEmittedTextCacheKey(
    text: String,
    style: TextStyle,
    spans: [TextSpan],
    wrapWidth: Float,
    scale: Float,
    imgState: (generation: UInt64, evictionCount: Int)
  ) -> EmittedTextCacheKey {
    EmittedTextCacheKey(
      text: text,
      style: style,
      spans: spans,
      wrapWidthBits: wrapWidth.bitPattern,
      scaleBits: scale.bitPattern,
      glyphRenderMode: glyphRenderMode,
      registryGeneration: textSystem.registryGeneration,
      atlasGeneration: textSystem.atlas.generation,
      imageAtlasGeneration: imgState.generation,
      imageAtlasEvictionCount: imgState.evictionCount
    )
  }

  private func rebindCachedTextInstances(
    _ cached: EmittedTextCacheEntry,
    payloadIndex: Int,
    into builder: inout CommitBuilderState
  ) -> [GPUInstance] {
    guard !cached.colorGlyphs.isEmpty else {
      return cached.instances
    }
    var out = cached.instances
    for cg in cached.colorGlyphs {
      let alloc = allocateInImageAtlas(cg.image)
      if let alloc, cg.instanceIndex < out.count {
        out[cg.instanceIndex].params.x = Float(alloc.pageIndex)
        out[cg.instanceIndex].uv = SIMD4<Float>(
          Float(alloc.x), Float(alloc.y), Float(alloc.width), Float(alloc.height)
        )
      }
      builder.imageRecords.append(
        CommitImageRecord(
          payloadIndex: payloadIndex,
          target: .textColorGlyph(instanceIndex: cg.instanceIndex),
          image: cg.image,
          allocation: alloc
        )
      )
    }
    return out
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
