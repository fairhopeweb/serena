import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaText

/// `@AppActor`-owned collaborator managing `ImageAtlas` packing, color-glyph atlas staging,
/// oversized standalone image fallback, and dirty page upload tracking across commits.
@AppActor
internal final class AppImageManager {
  internal static let maxImageDimension = 8_192
  private static let colorGlyphImageDomainHi: UInt64 = 0x434F_4C52_474C_5950

  private var imageAtlas: ImageAtlas?
  private let pageSize: Int?
  private let maxBytes: Int?
  private var lastAtlasGeneration: UInt64 = 0
  private var lastAtlasPageCount = 0
  private var hasUploadedAtlas = false
  private var lastStandaloneKeys: [ImageKey] = []

  internal init(pageSize: Int?, maxBytes: Int?) {
    self.imageAtlas = nil
    self.pageSize = pageSize.map { min(max($0, 4), Self.maxImageDimension) }
    self.maxBytes = maxBytes.map { max($0, 64) }
  }

  internal func currentAtlasBytes() -> UInt64 {
    guard let atlas = imageAtlas.take() else { return 0 }
    let bytes = UInt64(max(atlas.pageBytesUsed, 0))
    imageAtlas = consume atlas
    return bytes
  }

  internal func currentAtlasState() -> (generation: UInt64, evictionCount: Int) {
    guard let atlas = imageAtlas.take() else { return (0, 0) }
    let state = (atlas.generation, atlas.evictionCount)
    imageAtlas = consume atlas
    return state
  }

  internal func stageCanvasPrimitivesMedia(
    _ primitives: [CanvasPrimitive],
    payloadIndex: Int,
    isClipShape: Bool,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    textEmitter: AppTextEmitter,
    into builder: inout CommitBuilderState
  ) -> (
    stripped: [CanvasPrimitive],
    texts: [Int: [GPUInstance]],
    images: [Int: ResolvedNodeImage]
  ) {
    guard !primitives.isEmpty else { return ([], [:], [:]) }
    var stripped = primitives
    var texts: [Int: [GPUInstance]] = [:]
    var images: [Int: ResolvedNodeImage] = [:]
    for idx in primitives.indices {
      switch primitives[idx] {
      case .text(let string, let style, let origin, let maxWidth):
        if let emitted = textEmitter.stageCanvasTextPrimitive(
          string: string, style: style, origin: origin, maxWidth: maxWidth,
          primitiveIndex: idx, payloadIndex: payloadIndex, isClipShape: isClipShape,
          scale: scale, glyphRenderMode: glyphRenderMode, imageManager: self, into: &builder
        ) {
          texts[idx] = emitted
        }
      case .image(let nodeImage, let rect):
        let target: CommitImageTarget =
          isClipShape ? .clipShapePrimitive(index: idx) : .canvasPrimitive(index: idx)
        if rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite,
          rect.width > 0.0 && rect.height > 0.0,
          let resolved = stageNodeImage(
            nodeImage, payloadIndex: payloadIndex, target: target, into: &builder
          )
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
      case .rect, .circle, .capsule, .line, .triangle, .drawing:
        break
      }
    }
    return (stripped, texts, images)
  }

  internal func stageNodeImage(
    _ image: NodeImage,
    payloadIndex: Int,
    target: CommitImageTarget = .nodeBackground,
    into builder: inout CommitBuilderState
  ) -> ResolvedNodeImage? {
    if let id = image.externalTextureID {
      return ResolvedNodeImage(texture: id, contentMode: image.contentMode, nearest: image.nearest)
    }
    guard Self.isValidImageFramebuffer(image.framebuffer) else { return nil }
    let allocation = allocateInAtlas(image)
    builder.imageRecords.append(
      CommitImageRecord(
        payloadIndex: payloadIndex, target: target, image: image, allocation: allocation
      )
    )
    guard let allocation else { return nil }
    return ResolvedNodeImage(
      pageIndex: allocation.pageIndex,
      atlasOriginX: allocation.x,
      atlasOriginY: allocation.y,
      imageWidth: allocation.width,
      imageHeight: allocation.height,
      contentMode: image.contentMode,
      tint: image.tint,
      nearest: image.nearest
    )
  }

  internal func allocateInAtlas(_ image: NodeImage) -> ImageAtlasAllocation? {
    let w = image.framebuffer.width
    let h = image.framebuffer.height
    let (pixels, pOverflow) = w.multipliedReportingOverflow(by: h)
    let (imageBytes, bOverflow) = pixels.multipliedReportingOverflow(by: 4)
    let size = pageSize ?? ImageAtlas.defaultPageSize
    let fitsAtlas =
      !pOverflow && !bOverflow && imageBytes <= (maxBytes ?? ImageAtlas.defaultMaxBytes)
      && w + 2 <= size && h + 2 <= size
    guard fitsAtlas else { return nil }
    var atlas =
      imageAtlas.take()
      ?? ImageAtlas(pageWidth: pageSize, pageHeight: pageSize, maxBytes: maxBytes)
    let allocation = atlas.insert(key: image.key, framebuffer: image.framebuffer)
    imageAtlas = consume atlas
    return allocation
  }

}

extension AppImageManager {
  internal func stageInlineImage(
    _ image: NodeImage, rect: SIMD4<Float>
  ) -> (instance: GPUInstance, allocation: ImageAtlasAllocation?)? {
    guard Self.isValidImageFramebuffer(image.framebuffer) else { return nil }
    let allocation = allocateInAtlas(image)
    let resolved = ResolvedNodeImage(
      pageIndex: allocation?.pageIndex ?? 0,
      atlasOriginX: allocation?.x ?? 0, atlasOriginY: allocation?.y ?? 0,
      imageWidth: image.framebuffer.width, imageHeight: image.framebuffer.height,
      contentMode: image.contentMode, tint: image.tint, nearest: image.nearest
    )
    guard let geometry = SceneClipResolver.resolveImageGeometry(image: resolved, rectPx: rect)
    else { return nil }
    return (
      GPUInstance.image(
        rect: geometry.rect, uv: geometry.uv, pageIndex: resolved.pageIndex,
        tint: image.tint, nearest: image.nearest
      ), allocation
    )
  }

  internal func stageColorGlyphInAtlas(
    _ placement: ColorGlyphQuadPlacement
  ) -> (image: NodeImage, allocation: ImageAtlasAllocation?, instance: GPUInstance)? {
    let fb = placement.bitmap.framebuffer
    guard Self.isValidImageFramebuffer(fb) else { return nil }
    let key = ImageKey(
      lo: placement.bitmap.cacheKey, hi: Self.colorGlyphImageDomainHi,
      targetWidth: fb.width, targetHeight: fb.height
    )
    let nodeImage = NodeImage(
      key: key, framebuffer: fb, contentMode: .stretch, tint: nil, nearest: false
    )
    let allocation = allocateInAtlas(nodeImage)
    let pageIndex = allocation?.pageIndex ?? 0
    let uv =
      allocation.map {
        SIMD4<Float>(Float($0.x), Float($0.y), Float($0.width), Float($0.height))
      } ?? SIMD4<Float>(0.0, 0.0, Float(fb.width), Float(fb.height))
    let inst = GPUInstance.image(
      rect: placement.rect, uv: uv, pageIndex: pageIndex, radii: .zero, opacity: 1.0,
      tint: nil, nearest: false, premultiplied: false, clip: placement.clip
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
          payloadIndex: payloadIndex, target: makeTarget(instIdx),
          image: item.image, allocation: item.allocation
        )
      )
      cached.append(CachedColorGlyph(instanceIndex: instIdx, image: item.image))
    }
    return cached
  }

  internal func finalizeCommitImages(
    in builder: inout CommitBuilderState,
    forceFullSnapshot: Bool = false
  ) -> [RGBA8Framebuffer]? {
    var atlas = imageAtlas.take()
    let hasAtlasContent: Bool
    let basePageCount: Int
    if let unwrapped = atlas.take() {
      hasAtlasContent = unwrapped.entryCount > 0 || hasUploadedAtlas
      basePageCount = hasAtlasContent ? unwrapped.pageCount : 0
      atlas = consume unwrapped
    } else {
      hasAtlasContent = false
      basePageCount = 0
    }

    let (standalonePages, standaloneKeys) = resolveStandaloneImages(
      records: builder.imageRecords, atlas: &atlas,
      basePageCount: basePageCount, nodes: &builder.nodes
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
          || currentGeneration != lastAtlasGeneration
          || currentPageCount != lastAtlasPageCount
          || !hasUploadedAtlas)
      if hasAtlasContent {
        atlasPages = unwrapped.pages
        lastAtlasGeneration = currentGeneration
        lastAtlasPageCount = currentPageCount
        hasUploadedAtlas = true
      } else {
        atlasPages = []
      }
      imageAtlas = consume unwrapped
    } else {
      atlasDirty = false
      atlasPages = []
    }

    let standaloneChanged = standaloneKeys != lastStandaloneKeys
    guard forceFullSnapshot || atlasDirty || standaloneChanged else { return nil }
    lastStandaloneKeys = standaloneKeys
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
      if isRecordLiveInAtlas(record, atlas: &atlas) { continue }
      let standalonePageIndex: Int
      if let existing = standaloneIndexByKey[record.image.key] {
        standalonePageIndex = existing
      } else {
        standalonePageIndex = basePageCount + standalonePages.count
        standaloneIndexByKey[record.image.key] = standalonePageIndex
        standalonePages.append(record.image.framebuffer)
        standaloneKeys.append(record.image.key)
      }
      patchStandaloneTarget(record, standalonePageIndex: standalonePageIndex, nodes: &nodes)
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
        live.pageIndex == expected.pageIndex && live.x == expected.x
        && live.y == expected.y && live.generation == expected.generation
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
      atlasOriginX: 0, atlasOriginY: 0, imageWidth: fb.width, imageHeight: fb.height,
      contentMode: record.image.contentMode, tint: record.image.tint, nearest: record.image.nearest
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
        let rect = nodes[record.payloadIndex].textInstances[instIndex].rect
        nodes[record.payloadIndex].textInstances[instIndex].uv =
          SceneClipResolver.resolveImageGeometry(image: resolved, rectPx: rect)?.uv ?? fullTexelUV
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
      AppTextEmitter.patchTransitionGlyph(
        &nodes[record.payloadIndex].textTransition, list: \.staticInstances,
        index: idx, page: standalonePageIndex, uv: fullTexelUV
      )
    case .textTransitionOutgoingColorGlyph(let idx):
      AppTextEmitter.patchTransitionGlyph(
        &nodes[record.payloadIndex].textTransition, list: \.outgoingInstances,
        index: idx, page: standalonePageIndex, uv: fullTexelUV
      )
    case .textTransitionIncomingColorGlyph(let idx):
      AppTextEmitter.patchTransitionGlyph(
        &nodes[record.payloadIndex].textTransition, list: \.incomingInstances,
        index: idx, page: standalonePageIndex, uv: fullTexelUV
      )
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
}
