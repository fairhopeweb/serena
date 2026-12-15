import SerenaCore
package import SerenaRender

/// Positioned color-glyph quad and decoded RGBA8 bitmap emitted inline during text emission.
package struct ColorGlyphQuadPlacement: Sendable {
  /// Target quad `[x, y, width, height]` in device pixels.
  package var rect: SIMD4<Float>
  /// Active clip rect `[x0, y0, x1, y1]` in device pixels.
  package var clip: SIMD4<Float>
  /// Decoded or rasterized straight-sRGB RGBA8 color-glyph bitmap.
  package var bitmap: ColorGlyphBitmap

  package init(rect: SIMD4<Float>, clip: SIMD4<Float>, bitmap: ColorGlyphBitmap) {
    self.rect = rect
    self.clip = clip
    self.bitmap = bitmap
  }
}

/// `GPUInstance` emission and Windfoil outline compilation.
extension TextSystem {
  /// Emits 128-byte `GPUInstance` glyph quads and underline/strikethrough rects for `layout`.
  ///
  /// When `mode == .atlasR8` and a glyph's rasterized bounds exceed the atlas page dimensions,
  /// this automatically falls back to `.windfoilOutline` for that glyph instead of trapping.
  package mutating func emitInstances(
    for layout: TextLayout,
    style: TextStyle = TextStyle(),
    origin: SIMD2<Float> = .zero,
    mode: GlyphRenderMode = .atlasR8,
    outlineIndexMode: OutlineIndexMode = .referenceStoreIndex,
    clip: SIMD4<Float> = GPUInstance.noClip,
    deviceScale: Float = 1.0
  ) -> [GPUInstance] {
    emitInstances(
      for: layout,
      style: style,
      origin: origin,
      mode: mode,
      outlineIndexMode: outlineIndexMode,
      clip: clip,
      deviceScale: deviceScale,
      colorGlyphSink: nil
    )
  }

  /// Emits `GPUInstance` records for `layout`, routing inline color glyphs (`sbix`, `CBDT`,
  /// `COLR`+`CPAL`) through `colorGlyphSink` in exact run order before monochrome fallback.
  package mutating func emitInstances(
    for layout: TextLayout,
    style: TextStyle = TextStyle(),
    origin: SIMD2<Float> = .zero,
    mode: GlyphRenderMode = .atlasR8,
    outlineIndexMode: OutlineIndexMode = .referenceStoreIndex,
    clip: SIMD4<Float> = GPUInstance.noClip,
    deviceScale: Float = 1.0,
    colorGlyphSink: ((ColorGlyphQuadPlacement) -> GPUInstance?)?,
    inlineFragmentSink: (([TextInlineFragment]) -> Void)? = nil
  ) -> [GPUInstance] {
    inlineFragmentSink?(layout.inlineFragments)
    var unusedPlacements: [ColorGlyphQuadPlacement] = []
    return emitInstancesInternal(
      for: layout,
      style: style,
      origin: origin,
      mode: mode,
      outlineIndexMode: outlineIndexMode,
      clip: clip,
      deviceScale: deviceScale,
      colorGlyphSink: colorGlyphSink,
      collectColorGlyphs: false,
      colorGlyphsOut: &unusedPlacements
    )
  }

  /// Emits monochrome glyph/decoration instances and collects all inline `ColorGlyphQuadPlacement`s
  /// separately for direct CPU/GPU inspection and staging.
  package mutating func emitInstancesWithColorGlyphs(
    for layout: TextLayout,
    style: TextStyle = TextStyle(),
    origin: SIMD2<Float> = .zero,
    mode: GlyphRenderMode = .atlasR8,
    outlineIndexMode: OutlineIndexMode = .referenceStoreIndex,
    clip: SIMD4<Float> = GPUInstance.noClip,
    deviceScale: Float = 1.0
  ) -> (instances: [GPUInstance], colorGlyphs: [ColorGlyphQuadPlacement]) {
    var colorGlyphs: [ColorGlyphQuadPlacement] = []
    let instances = emitInstancesInternal(
      for: layout,
      style: style,
      origin: origin,
      mode: mode,
      outlineIndexMode: outlineIndexMode,
      clip: clip,
      deviceScale: deviceScale,
      colorGlyphSink: nil,
      collectColorGlyphs: true,
      colorGlyphsOut: &colorGlyphs
    )
    return (instances, colorGlyphs)
  }

  /// Convenience helper laying out and emitting monochrome instances + collected color glyphs.
  package mutating func emitInstancesWithColorGlyphs(
    text: String,
    spans: [TextSpan] = [],
    style: TextStyle = TextStyle(),
    origin: SIMD2<Float> = .zero,
    maxWidth: Float? = nil,
    mode: GlyphRenderMode = .atlasR8,
    outlineIndexMode: OutlineIndexMode = .referenceStoreIndex,
    clip: SIMD4<Float> = GPUInstance.noClip,
    deviceScale: Float = 1.0
  ) -> (instances: [GPUInstance], colorGlyphs: [ColorGlyphQuadPlacement]) {
    let laidOut = layout(text: text, spans: spans, style: style, maxWidth: maxWidth)
    return emitInstancesWithColorGlyphs(
      for: laidOut,
      style: style,
      origin: origin,
      mode: mode,
      outlineIndexMode: outlineIndexMode,
      clip: clip,
      deviceScale: deviceScale
    )
  }

  /// Convenience helper laying out and emitting `GPUInstance` records in one call.
  package mutating func emitInstances(
    text: String,
    spans: [TextSpan] = [],
    style: TextStyle = TextStyle(),
    origin: SIMD2<Float> = .zero,
    maxWidth: Float? = nil,
    mode: GlyphRenderMode = .atlasR8,
    outlineIndexMode: OutlineIndexMode = .referenceStoreIndex,
    clip: SIMD4<Float> = GPUInstance.noClip,
    deviceScale: Float = 1.0
  ) -> [GPUInstance] {
    emitInstances(
      text: text,
      spans: spans,
      style: style,
      origin: origin,
      maxWidth: maxWidth,
      mode: mode,
      outlineIndexMode: outlineIndexMode,
      clip: clip,
      deviceScale: deviceScale,
      colorGlyphSink: nil
    )
  }

  /// Convenience helper laying out and emitting `GPUInstance` records with inline `colorGlyphSink`.
  package mutating func emitInstances(
    text: String,
    spans: [TextSpan] = [],
    style: TextStyle = TextStyle(),
    origin: SIMD2<Float> = .zero,
    maxWidth: Float? = nil,
    mode: GlyphRenderMode = .atlasR8,
    outlineIndexMode: OutlineIndexMode = .referenceStoreIndex,
    clip: SIMD4<Float> = GPUInstance.noClip,
    deviceScale: Float = 1.0,
    colorGlyphSink: ((ColorGlyphQuadPlacement) -> GPUInstance?)?,
    inlineFragmentSink: (([TextInlineFragment]) -> Void)? = nil
  ) -> [GPUInstance] {
    let laidOut = layout(text: text, spans: spans, style: style, maxWidth: maxWidth)
    return emitInstances(
      for: laidOut,
      style: style,
      origin: origin,
      mode: mode,
      outlineIndexMode: outlineIndexMode,
      clip: clip,
      deviceScale: deviceScale,
      colorGlyphSink: colorGlyphSink,
      inlineFragmentSink: inlineFragmentSink
    )
  }
}

extension TextSystem {
  private mutating func emitInstancesInternal(
    for layout: TextLayout,
    style: TextStyle,
    origin: SIMD2<Float>,
    mode: GlyphRenderMode,
    outlineIndexMode: OutlineIndexMode,
    clip: SIMD4<Float>,
    deviceScale: Float,
    colorGlyphSink: ((ColorGlyphQuadPlacement) -> GPUInstance?)?,
    collectColorGlyphs: Bool,
    colorGlyphsOut: inout [ColorGlyphQuadPlacement]
  ) -> [GPUInstance] {
    guard origin.x.isFinite && origin.y.isFinite && deviceScale.isFinite && deviceScale > 0.0 else {
      return []
    }
    let defaultFace = resolveFontCached(for: style)
    let z = max(deviceScale, 0.25)
    let baselineOffset = style.baselineOffset.isFinite ? style.baselineOffset : 0.0
    if !defersOutlineEviction {
      prepareOutlinesForLayout(layout, style: style, defaultFace: defaultFace)
    }

    var instances: [GPUInstance] = []
    let estimatedGlyphs = layout.lines.reduce(0) { $0 + $1.glyphs.count }
    instances.reserveCapacity(estimatedGlyphs)

    for line in layout.lines {
      for glyph in line.glyphs where glyph.glyphID != .max {
        guard glyph.fontSize.isFinite && glyph.fontSize > 0.0,
          glyph.x.isFinite && glyph.baselineY.isFinite
        else {
          continue
        }
        let face = resolveGlyphFace(glyph: glyph, style: style, defaultFace: defaultFace)
        let penX = origin.x + glyph.x * z
        let baseY = origin.y + (glyph.baselineY - baselineOffset) * z
        guard penX.isFinite && baseY.isFinite else { continue }

        let emittedColor = emitColorGlyphIfPresent(
          face: face, glyph: glyph, penX: penX, baselineY: baseY, deviceScale: z, clip: clip,
          colorGlyphSink: colorGlyphSink, collectColorGlyphs: collectColorGlyphs,
          instances: &instances, colorGlyphsOut: &colorGlyphsOut
        )

        if !emittedColor {
          let skew: Float = (glyph.fontStyle != .normal && face.fontStyle == .normal) ? 0.21 : 0.0
          let rec = ensureCompiledOutline(face: face, glyphID: glyph.glyphID, skew: skew)
          let scale = face.metrics.scale(forFontSize: glyph.fontSize)
          if scale.isFinite && scale > 0.0, rec.recordIndex >= 0 && !rec.bounds.isEmpty,
            let inst = emitGlyphInstance(
              face: face, glyph: glyph, record: rec, penX: penX, baselineY: baseY,
              scale: scale, skew: skew, deviceScale: z, mode: mode,
              outlineIndexMode: outlineIndexMode, clip: clip
            )
          {
            instances.append(inst)
          }
        }
        appendDecorations(
          for: glyph, face: face, penX: penX, baselineY: baseY,
          deviceScale: z, clip: clip, into: &instances
        )
      }
    }
    return instances
  }

  /// At most one full rebuild per commit. The rebuilt working set may itself exceed the target;
  /// retaining it until the next commit keeps every live instance's record index valid.
  package mutating func evictExcessOutlines() -> Bool {
    guard compiledOutlines.count > cacheBudget.maxCompiledOutlines else { return false }
    resetOutlineStores()
    return true
  }

  private mutating func resetOutlineStores() {
    compiledOutlines.removeAll(keepingCapacity: true)
    outlineStore = WindfoilOutlineStore()
    packedOutlineStore = WindfoilPackedStore()
    outlineStoreGeneration &+= 1
  }

  private mutating func prepareOutlinesForLayout(
    _ layout: TextLayout,
    style: TextStyle,
    defaultFace: SFNTFontFace
  ) {
    // Standalone emission pins the store for one layout. If preflight fills it, the emission
    // pass rebuilds only the live outlines without invoking a color glyph sink twice.
    for line in layout.lines {
      for glyph in line.glyphs where glyph.glyphID != .max {
        guard glyph.fontSize.isFinite && glyph.fontSize > 0.0,
          glyph.x.isFinite && glyph.baselineY.isFinite
        else { continue }
        let face = resolveGlyphFace(glyph: glyph, style: style, defaultFace: defaultFace)
        let skew: Float = (glyph.fontStyle != .normal && face.fontStyle == .normal) ? 0.21 : 0.0
        _ = ensureCompiledOutline(face: face, glyphID: glyph.glyphID, skew: skew)
        if evictExcessOutlines() { return }
      }
    }
  }

  private func emitColorGlyphIfPresent(
    face: SFNTFontFace,
    glyph: PositionedGlyph,
    penX: Float,
    baselineY: Float,
    deviceScale z: Float,
    clip: SIMD4<Float>,
    colorGlyphSink: ((ColorGlyphQuadPlacement) -> GPUInstance?)?,
    collectColorGlyphs: Bool,
    instances: inout [GPUInstance],
    colorGlyphsOut: inout [ColorGlyphQuadPlacement]
  ) -> Bool {
    guard face.hasColorGlyphs && (colorGlyphSink != nil || collectColorGlyphs),
      let placement = makeColorGlyphPlacement(
        face: face, glyph: glyph, penX: penX, baselineY: baselineY, deviceScale: z, clip: clip
      )
    else {
      return false
    }
    if collectColorGlyphs {
      colorGlyphsOut.append(placement)
      return true
    }
    if let sink = colorGlyphSink, let inst = sink(placement) {
      instances.append(inst)
      return true
    }
    return false
  }

  private func makeColorGlyphPlacement(
    face: SFNTFontFace,
    glyph: PositionedGlyph,
    penX: Float,
    baselineY: Float,
    deviceScale z: Float,
    clip: SIMD4<Float>
  ) -> ColorGlyphQuadPlacement? {
    let pixelSize = glyph.fontSize * z
    guard pixelSize.isFinite && pixelSize > 0.0,
      let bitmap = face.colorGlyph(
        for: glyph.glyphID, pixelSize: pixelSize, foregroundColor: glyph.color
      )
    else {
      return nil
    }
    let rect = SIMD4<Float>(
      penX + bitmap.bearingX,
      baselineY - bitmap.bearingY,
      bitmap.displayWidth,
      bitmap.displayHeight
    )
    guard rect.x.isFinite && rect.y.isFinite && rect.z.isFinite && rect.w.isFinite,
      rect.z > 0.0 && rect.w > 0.0
    else {
      return nil
    }
    return ColorGlyphQuadPlacement(rect: rect, clip: clip, bitmap: bitmap)
  }

  private mutating func resolveGlyphFace(
    glyph: PositionedGlyph,
    style: TextStyle,
    defaultFace: SFNTFontFace
  ) -> SFNTFontFace {
    if glyph.faceID != 0, let exact = fontFace(forID: glyph.faceID) {
      return exact
    }
    if glyph.weight != style.weight || glyph.fontStyle != style.style {
      var spanStyle = style
      spanStyle.weight = glyph.weight
      spanStyle.style = glyph.fontStyle
      return resolveFontCached(for: spanStyle)
    }
    return defaultFace
  }

  /// Creates a `@Sendable` outline evaluator backed by `packedOutlineStore`
  /// for verifying `.packedTexelOffset` instances matching `ShadersWGSL.outlineWGSL`.
  package func makePackedOutlineEvaluator() -> (@Sendable (GPUInstance, SIMD2<Float>) -> Float) {
    let storeSnapshot = packedOutlineStore
    return { instance, point in
      let z = instance.radii.w
      guard z.isFinite && z > 0.0 && instance.border.x.isFinite && instance.border.x >= 0.0 else {
        return 0.0
      }
      let mode = UInt32(max(min((instance.border.w + 0.5).rounded(.down), 16.0), 0.0))
      let across: Float = mode == 3 ? 3.0 : 1.0
      let local = SIMD2((point.x - instance.radii.x) / across / z, (instance.radii.y - point.y) / z)
      let hw = 0.5 / z
      guard let recOffset = UInt32(exactly: instance.border.x.rounded(.down)) else { return 0.0 }
      return storeSnapshot.coverage(
        recordOffset: recOffset, local: local, scale: instance.radii.z, hw: hw, hx: hw
      )
    }
  }

  private mutating func ensureCompiledOutline(
    face: SFNTFontFace,
    glyphID: UInt32,
    skew: Float
  ) -> CachedOutlineRecord {
    let key = CachedOutlineKey(faceID: face.faceID, glyphID: glyphID, skewBits: skew.bitPattern)
    if let cached = compiledOutlines[key] { return cached }
    guard let outline = face.outline(for: glyphID), !outline.isEmpty else {
      let empty = CachedOutlineRecord(recordIndex: -1, packedOffset: 0, bounds: .zero)
      compiledOutlines[key] = empty
      return empty
    }
    let compiled = OutlineCompiler.compileAndRegister(outline, into: &outlineStore, skew: skew)
    let packedOffset = packedOutlineStore.append(compiled)
    let record = CachedOutlineRecord(
      recordIndex: compiled.recordIndex,
      packedOffset: packedOffset,
      bounds: compiled.bounds
    )
    compiledOutlines[key] = record
    return record
  }
}

extension TextSystem {
  private mutating func emitGlyphInstance(
    face: SFNTFontFace,
    glyph: PositionedGlyph,
    record: CachedOutlineRecord,
    penX: Float,
    baselineY: Float,
    scale: Float,
    skew: Float,
    deviceScale z: Float,
    mode: GlyphRenderMode,
    outlineIndexMode: OutlineIndexMode,
    clip: SIMD4<Float>
  ) -> GPUInstance? {
    if mode == .atlasR8 {
      let effectiveScale = scale * z
      let fontSizePx = glyph.fontSize * z
      if effectiveScale.isFinite && fontSizePx.isFinite {
        let snappedX = penX.rounded(.down)
        let fracX = penX - snappedX
        let subpx = UInt8(min(max((fracX * 4.0).rounded(.down), 0.0), 3.0))
        let skewDeg = Int8(min(max((skew * 57.3).rounded(), -60.0), 60.0))
        let fill = glyph.color.simd
        let luminance = 0.2126 * fill.x + 0.7152 * fill.y + 0.0722 * fill.z
        let isLightOnDark = luminance > 0.5
        let atlasKey = atlas.makeCacheKey(
          faceID: face.faceID,
          glyphID: glyph.glyphID,
          fontSize: fontSizePx,
          subpixelX: subpx,
          skew: skewDeg,
          isLightOnDark: isLightOnDark
        )
        let entry = atlas.rasterizeAndCache(
          key: atlasKey,
          outlineStore: outlineStore,
          recordIndex: record.recordIndex,
          bounds: record.bounds,
          scale: effectiveScale
        )
        if !entry.isEmpty {
          let rect = SIMD4<Float>(
            snappedX + Float(entry.bearingX),
            baselineY.rounded() - Float(entry.bearingY),
            Float(entry.width),
            Float(entry.height)
          )
          return GPUInstance(
            rect: rect,
            radii: .zero,
            fill: glyph.color.simd,
            border: .zero,
            params: SIMD4(0, PrimitiveKind.glyph.shaderValue, Float(entry.pageIndex), 1.0),
            uv: SIMD4(Float(entry.x), Float(entry.y), 0, 0),
            clip: clip,
            fade: .zero
          )
        }
      }
    }
    return emitWindfoilOutlineInstance(
      glyph: glyph,
      record: record,
      penX: penX,
      baselineY: baselineY,
      scale: scale,
      deviceScale: z,
      outlineIndexMode: outlineIndexMode,
      clip: clip
    )
  }

  private func emitWindfoilOutlineInstance(
    glyph: PositionedGlyph,
    record: CachedOutlineRecord,
    penX: Float,
    baselineY: Float,
    scale: Float,
    deviceScale z: Float,
    outlineIndexMode: OutlineIndexMode,
    clip: SIMD4<Float>
  ) -> GPUInstance? {
    let b = record.bounds
    let x0 = penX + b.minX * scale * z - 1.0
    let x1 = penX + b.maxX * scale * z + 1.0
    let y0 = baselineY - b.maxY * scale * z - 1.0
    let y1 = baselineY - b.minY * scale * z + 1.0
    guard x0.isFinite && x1.isFinite && y0.isFinite && y1.isFinite else { return nil }
    let recordField: Float =
      switch outlineIndexMode {
      case .referenceStoreIndex: Float(record.recordIndex)
      case .packedTexelOffset: Float(record.packedOffset)
      }
    return GPUInstance(
      rect: SIMD4(x0, y0, max(x1 - x0, 1.0), max(y1 - y0, 1.0)),
      radii: SIMD4(penX, baselineY, scale, z),
      fill: glyph.color.simd,
      border: SIMD4(recordField, 0, 0, 0),
      params: SIMD4(0, PrimitiveKind.glyph.shaderValue, 0, 1.0),
      uv: .zero,
      clip: clip,
      fade: .zero
    )
  }

  private func appendDecorations(
    for glyph: PositionedGlyph,
    face: SFNTFontFace,
    penX: Float,
    baselineY: Float,
    deviceScale z: Float,
    clip: SIMD4<Float>,
    into out: inout [GPUInstance]
  ) {
    let w = glyph.advance * z
    let scale = face.metrics.scale(forFontSize: glyph.fontSize) * z
    guard w.isFinite && w > 0.0 && scale.isFinite && scale > 0.0 else { return }
    let thickness = max(face.metrics.underlineThickness * scale, 1.0)
    guard thickness.isFinite else { return }
    if glyph.underline {
      let y = baselineY - face.metrics.underlinePosition * scale
      if y.isFinite {
        out.append(
          GPUInstance.roundedRect(
            rect: SIMD4(penX, y, w, thickness), fill: glyph.color, clip: clip
          )
        )
      }
    }
    if glyph.strikethrough {
      let y = baselineY - face.metrics.xHeight * 0.55 * scale
      if y.isFinite {
        out.append(
          GPUInstance.roundedRect(
            rect: SIMD4(penX, y, w, thickness), fill: glyph.color, clip: clip
          )
        )
      }
    }
  }
}
