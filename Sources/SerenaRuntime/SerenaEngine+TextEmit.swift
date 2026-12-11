import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaText

extension AppSession {
  internal func emitLocalTextInstances(
    for node: NodeDescriptor,
    rect: LayoutRect,
    scale: Float,
    payloadIndex: Int,
    into builder: inout CommitBuilderState
  ) -> SharedGlyphInstances {
    guard let (text, textStyle) = node.text else {
      emittedTextCacheByNodeID.removeValue(forKey: node.id)
      return .empty
    }
    guard !text.isEmpty, rect.width > 0 && rect.height > 0 else {
      return .empty
    }
    let wrapWidth = Self.computeTextWrapWidth(node: node, rect: rect)
    let imgStateStart = currentImageAtlasState()
    let lookupKey = makeEmittedTextCacheKey(
      wrapWidth: wrapWidth, scale: scale, imgState: imgStateStart
    )
    if let cached = emittedTextCacheByNodeID[node.id], cached.key == lookupKey {
      return rebindCachedTextInstances(cached, payloadIndex: payloadIndex, into: &builder)
    }
    let poolKey = makeSharedTextPoolKey(
      text: text, style: textStyle, spans: node.textSpans, wrapWidth: wrapWidth, scale: scale
    )
    if let poolKey, let pooled = sharedTextPool[poolKey] {
      emittedTextCacheByNodeID[node.id] = EmittedTextCacheEntry(
        key: lookupKey, sharedInstances: pooled, colorGlyphs: []
      )
      return pooled
    }
    return emitAndCacheTextInstances(
      node: node, text: text, textStyle: textStyle, wrapWidth: wrapWidth, scale: scale,
      imgStateStart: imgStateStart, poolKey: poolKey, payloadIndex: payloadIndex, into: &builder
    )
  }

  private static func computeTextWrapWidth(node: NodeDescriptor, rect: LayoutRect) -> Float {
    let horizontalInset =
      Self.finiteNonNegative(node.style.padding.leading)
      + Self.finiteNonNegative(node.style.padding.trailing)
      + Self.finiteNonNegative(node.style.border.leading)
      + Self.finiteNonNegative(node.style.border.trailing)
    let contentWidth = max(0, rect.width - horizontalInset)
    return contentWidth > 0 ? (contentWidth + 0.01) : 0.0
  }

  private func makeSharedTextPoolKey(
    text: String,
    style: TextStyle,
    spans: [TextSpan],
    wrapWidth: Float,
    scale: Float
  ) -> SharedTextPoolKey? {
    if sharedTextPoolAtlasGen != textSystem.atlas.generation
      || sharedTextPoolRegistryGen != textSystem.registryGeneration
    {
      sharedTextPool.removeAll(keepingCapacity: true)
      sharedTextPoolAtlasGen = textSystem.atlas.generation
      sharedTextPoolRegistryGen = textSystem.registryGeneration
    }
    guard spans.isEmpty && text.utf8.count <= 32 else { return nil }
    return SharedTextPoolKey(
      text: text,
      style: internTextStyle(style),
      wrapWidthBits: wrapWidth.bitPattern,
      scaleBits: scale.bitPattern,
      glyphRenderMode: glyphRenderMode
    )
  }

  private func emitAndCacheTextInstances(
    node: NodeDescriptor,
    text: String,
    textStyle: TextStyle,
    wrapWidth: Float,
    scale: Float,
    imgStateStart: (generation: UInt64, evictionCount: Int),
    poolKey: SharedTextPoolKey?,
    payloadIndex: Int,
    into builder: inout CommitBuilderState
  ) -> SharedGlyphInstances {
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
    let shared = emitted.isEmpty ? SharedGlyphInstances.empty : SharedGlyphInstances(emitted)
    let cachedColorGlyphs =
      staged.isEmpty
      ? []
      : recordStagedColorGlyphs(
        instances: shared.instances,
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
        wrapWidth: wrapWidth, scale: scale, imgState: imgStateEnd
      )
      emittedTextCacheByNodeID[node.id] = EmittedTextCacheEntry(
        key: storedKey, sharedInstances: shared, colorGlyphs: cachedColorGlyphs
      )
      if let poolKey, cachedColorGlyphs.isEmpty, sharedTextPool.count < 2_048 {
        sharedTextPool[poolKey] = shared
      }
    } else {
      emittedTextCacheByNodeID.removeValue(forKey: node.id)
    }
    return shared
  }

  private func makeEmittedTextCacheKey(
    wrapWidth: Float,
    scale: Float,
    imgState: (generation: UInt64, evictionCount: Int)
  ) -> EmittedTextCacheKey {
    EmittedTextCacheKey(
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
  ) -> SharedGlyphInstances {
    guard !cached.colorGlyphs.isEmpty else {
      return cached.sharedInstances
    }
    var out = cached.sharedInstances.instances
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
    return out.isEmpty ? .empty : SharedGlyphInstances(out)
  }
}
