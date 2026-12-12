import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaText

/// `@AppActor`-owned collaborator managing `TextSystem`, font policy & async font loading,
/// leaf measurement, glyph emission, text hit-testing, selection highlights, and text transitions.
@AppActor
internal final class AppTextEmitter {
  internal var textSystem: TextSystem
  internal var textByLayoutID: [LayoutNodeID: CachedTextSpec] = [:]
  private var internedTextStyles: [TextStyle: SharedTextStyle] = [:]
  internal var previousTextTransitionByNodeID: [NodeID: PreviousTextTransitionState] = [:]
  internal var readOnlySelectionHighlights: [NodeID: (range: Range<Int>, color: Color)] = [:]
  internal var selectionHighlightEpoch: UInt64 = 0
  internal var horizontalReveal: (leaf: NodeID, offset: Float)?
  internal var atlasRevision: UInt64 = 0
  private var lastAtlasRasterizedCount = 0
  private var lastAtlasGeneration: UInt64 = 0

  internal init(
    cacheBudget: TextCacheBudget,
    fontResolutionPolicy: FontResolutionPolicy,
    systemFontCatalog: SystemFontCatalog
  ) {
    self.textSystem = TextSystem(
      cacheBudget: cacheBudget,
      fontResolutionPolicy: fontResolutionPolicy,
      systemFontCatalog: systemFontCatalog
    )
    // Text nodes, canvas primitives and transitions share one store for the entire collect pass.
    textSystem.defersOutlineEviction = true
  }

  internal var stats: TextCacheStats { textSystem.stats }
  internal var registryGeneration: UInt64 { textSystem.registryGeneration }
  internal var atlasGeneration: UInt64 { textSystem.atlas.generation }
  internal var atlasEvictionCount: Int { textSystem.atlas.evictionCount }
  internal var outlineStoreGeneration: UInt64 { textSystem.outlineStoreGeneration }

  internal var outlineSnapshot: WindfoilOutlineStore? {
    textSystem.outlineStore.records.isEmpty ? nil : textSystem.outlineStore
  }

  internal var glyphAtlasBytes: UInt64 {
    UInt64(max(textSystem.atlas.bytesUsed, 0))
  }

  internal var estimatedRetainedTextSpecBytes: UInt64 {
    UInt64(textByLayoutID.count) &* UInt64(MemoryLayout<CachedTextSpec>.stride)
  }

  internal func beginAtlasFrame() {
    textSystem.atlas.beginFrame()
  }

  internal func internStyle(_ style: TextStyle) -> SharedTextStyle {
    if let existing = internedTextStyles[style] { return existing }
    if internedTextStyles.count >= 512 {
      internedTextStyles.removeAll(keepingCapacity: true)
    }
    let created = SharedTextStyle(style)
    internedTextStyles[style] = created
    return created
  }

  internal func reconcileText(
    for node: NodeDescriptor,
    layoutID: LayoutNodeID,
    layoutStore: inout LayoutStore,
    subtreeCache: SubtreeReconcileCache
  ) {
    if let (text, textStyle) = node.text {
      let spec = CachedTextSpec(
        source: CachedTextSource(text: text), sharedStyle: internStyle(textStyle),
        spans: node.textSpans
      )
      if textByLayoutID[layoutID] != spec {
        textByLayoutID[layoutID] = spec
        subtreeCache.removeEmittedText(for: node.id)
        layoutStore.markDirty(layoutID)
      }
    } else if textByLayoutID.removeValue(forKey: layoutID) != nil {
      subtreeCache.removeEmittedText(for: node.id)
      layoutStore.markDirty(layoutID)
    }
  }

  internal func pruneNode(_ nodeID: NodeID, layoutID: LayoutNodeID?) {
    if let layoutID { textByLayoutID.removeValue(forKey: layoutID) }
    readOnlySelectionHighlights.removeValue(forKey: nodeID)
    if horizontalReveal?.leaf == nodeID { horizontalReveal = nil }
    previousTextTransitionByNodeID.removeValue(forKey: nodeID)
  }

  internal func markAllTextNodesDirty(in layoutStore: inout LayoutStore) {
    for layoutID in textByLayoutID.keys {
      layoutStore.markDirty(layoutID)
    }
  }

  internal func measureLeaf(layoutID: LayoutNodeID, availableWidth: AvailableSpace)
    -> LeafMeasurement
  {
    guard let spec = textByLayoutID[layoutID] else { return .zero }
    let maxWidth: Float? =
      switch availableWidth {
      case .definite(let width): width
      case .minContent: 0
      case .maxContent: nil
      }
    let measured = textSystem.measureWithBaselines(
      text: spec.text, spans: spec.spans, style: spec.style, maxWidth: maxWidth
    )
    return LeafMeasurement(
      size: measured.size,
      firstBaseline: measured.firstBaseline,
      lastBaseline: measured.lastBaseline
    )
  }

  internal func snapshotAtlasIfChanged(forceFullSnapshot: Bool = false) -> ([GlyphPage], UInt64) {
    let currentRasterized = textSystem.atlas.rasterizedCount
    let currentGen = textSystem.atlas.generation
    guard currentRasterized > 0 else {
      return ([], forceFullSnapshot ? 0 : atlasRevision)
    }
    if forceFullSnapshot || currentRasterized != lastAtlasRasterizedCount
      || currentGen != lastAtlasGeneration
    {
      atlasRevision &+= 1
      lastAtlasRasterizedCount = currentRasterized
      lastAtlasGeneration = currentGen
      return (textSystem.atlas.glyphPages(), atlasRevision)
    }
    return ([], atlasRevision)
  }

  internal func emitLocalTextInstances(
    for node: NodeDescriptor,
    rect: LayoutRect,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    payloadIndex: Int,
    subtreeCache: SubtreeReconcileCache,
    imageManager: AppImageManager,
    into builder: inout CommitBuilderState
  ) -> SharedGlyphInstances {
    guard let (text, textStyle) = node.text else {
      subtreeCache.removeEmittedText(for: node.id)
      return .empty
    }
    guard !text.isEmpty, rect.width > 0 && rect.height > 0 else { return .empty }
    let wrapWidth = Self.computeTextWrapWidth(node: node, rect: rect)
    let imgStateStart = imageManager.currentAtlasState()
    let lookupKey = makeEmittedTextCacheKey(
      wrapWidth: wrapWidth, scale: scale, glyphRenderMode: glyphRenderMode, imgState: imgStateStart
    )
    if let cached = subtreeCache.lookupEmittedText(for: node.id, matching: lookupKey) {
      return rebindCachedTextInstances(
        cached, payloadIndex: payloadIndex, imageManager: imageManager, into: &builder
      )
    }
    let poolKey = subtreeCache.makeSharedTextPoolKey(
      text: text, style: internStyle(textStyle), spans: node.textSpans,
      wrapWidth: wrapWidth, scale: scale, glyphRenderMode: glyphRenderMode,
      atlasGeneration: textSystem.atlas.generation,
      registryGeneration: textSystem.registryGeneration
    )
    if let poolKey, let pooled = subtreeCache.lookupSharedTextPool(poolKey) {
      subtreeCache.storeEmittedText(
        for: node.id,
        entry: EmittedTextCacheEntry(key: lookupKey, sharedInstances: pooled, colorGlyphs: [])
      )
      return pooled
    }
    return emitAndCacheTextInstances(
      node: node, text: text, textStyle: textStyle, wrapWidth: wrapWidth, scale: scale,
      glyphRenderMode: glyphRenderMode, imgStateStart: imgStateStart, poolKey: poolKey,
      payloadIndex: payloadIndex, subtreeCache: subtreeCache, imageManager: imageManager,
      into: &builder
    )
  }

  internal func stageCanvasTextPrimitive(
    string: String,
    style: TextStyle,
    origin: SIMD2<Float>,
    maxWidth: Float?,
    primitiveIndex: Int,
    payloadIndex: Int,
    isClipShape: Bool,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    imageManager: AppImageManager,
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
        guard let item = imageManager.stageColorGlyphInAtlas(placement) else { return nil }
        staged.append((item.image, item.allocation))
        return item.instance
      }
    )
    if !staged.isEmpty {
      _ = imageManager.recordStagedColorGlyphs(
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

  private func emitAndCacheTextInstances(
    node: NodeDescriptor,
    text: String,
    textStyle: TextStyle,
    wrapWidth: Float,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    imgStateStart: (generation: UInt64, evictionCount: Int),
    poolKey: SharedTextPoolKey?,
    payloadIndex: Int,
    subtreeCache: SubtreeReconcileCache,
    imageManager: AppImageManager,
    into builder: inout CommitBuilderState
  ) -> SharedGlyphInstances {
    let startEvictions = textSystem.atlas.evictionCount
    var staged: [(image: NodeImage, allocation: ImageAtlasAllocation?)] = []
    let emitted = textSystem.emitInstances(
      text: text, spans: node.textSpans, style: textStyle, origin: .zero, maxWidth: wrapWidth,
      mode: glyphRenderMode, clip: GPUInstance.noClip, deviceScale: scale,
      colorGlyphSink: { placement in
        guard let item = imageManager.stageColorGlyphInAtlas(placement) else { return nil }
        staged.append((item.image, item.allocation))
        return item.instance
      }
    )
    let shared = emitted.isEmpty ? SharedGlyphInstances.empty : SharedGlyphInstances(emitted)
    let cachedColorGlyphs =
      staged.isEmpty
      ? []
      : imageManager.recordStagedColorGlyphs(
        instances: shared.instances, staged: staged, payloadIndex: payloadIndex,
        makeTarget: { .textColorGlyph(instanceIndex: $0) }, into: &builder
      )
    let imgStateEnd = imageManager.currentAtlasState()
    if textSystem.atlas.evictionCount == startEvictions
      && imgStateEnd.evictionCount == imgStateStart.evictionCount
    {
      let storedKey = makeEmittedTextCacheKey(
        wrapWidth: wrapWidth, scale: scale, glyphRenderMode: glyphRenderMode, imgState: imgStateEnd
      )
      subtreeCache.storeEmittedText(
        for: node.id,
        entry: EmittedTextCacheEntry(
          key: storedKey, sharedInstances: shared, colorGlyphs: cachedColorGlyphs
        )
      )
      if let poolKey, cachedColorGlyphs.isEmpty {
        subtreeCache.storeSharedTextPool(poolKey, instances: shared)
      }
    } else {
      subtreeCache.removeEmittedText(for: node.id)
    }
    return shared
  }

  private func makeEmittedTextCacheKey(
    wrapWidth: Float,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    imgState: (generation: UInt64, evictionCount: Int)
  ) -> EmittedTextCacheKey {
    EmittedTextCacheKey(
      wrapWidthBits: wrapWidth.bitPattern, scaleBits: scale.bitPattern,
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
    imageManager: AppImageManager,
    into builder: inout CommitBuilderState
  ) -> SharedGlyphInstances {
    guard !cached.colorGlyphs.isEmpty else { return cached.sharedInstances }
    var out = cached.sharedInstances.instances
    for cg in cached.colorGlyphs {
      let alloc = imageManager.allocateInAtlas(cg.image)
      if let alloc, cg.instanceIndex < out.count {
        out[cg.instanceIndex].params.x = Float(alloc.pageIndex)
        out[cg.instanceIndex].uv = SIMD4<Float>(
          Float(alloc.x), Float(alloc.y), Float(alloc.width), Float(alloc.height)
        )
      }
      builder.imageRecords.append(
        CommitImageRecord(
          payloadIndex: payloadIndex, target: .textColorGlyph(instanceIndex: cg.instanceIndex),
          image: cg.image, allocation: alloc
        )
      )
    }
    return out.isEmpty ? .empty : SharedGlyphInstances(out)
  }

  internal static func computeTextWrapWidth(node: NodeDescriptor, rect: LayoutRect) -> Float {
    let horizontalInset =
      AppSession.finiteNonNegative(node.style.padding.leading)
      + AppSession.finiteNonNegative(node.style.padding.trailing)
      + AppSession.finiteNonNegative(node.style.border.leading)
      + AppSession.finiteNonNegative(node.style.border.trailing)
    let contentWidth = max(0, rect.width - horizontalInset)
    return contentWidth > 0 ? (contentWidth + 0.01) : 0.0
  }
}
