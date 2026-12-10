/// Pure-Swift OpenType `GSUB` + `GPOS` + `GDEF` shaping engine invoked by `PureSwiftShaperBackend`.
public enum OpenTypeShaper {
  internal struct BufferGlyph {
    var glyphID: UInt32
    var cluster: Int
    var byteLength: Int
    var isWhitespace: Bool
    var joiningForm: ArabicJoiningForm
    var xAdvance: Float
    var yAdvance: Float
    var xOffset: Float
    var yOffset: Float
  }

  /// Shapes a uniform-face text run using parsed OpenType `GDEF`, `GSUB`, and `GPOS` tables.
  public static func shapeRun(
    _ request: ShapingRunRequest,
    face: any FontFace,
    tables: OpenTypeLayoutTables
  ) -> [ShapedGlyph] {
    guard !request.text.isEmpty else { return [] }
    let scriptRuns = UnicodeSegmentation.splitScriptRuns(in: request.text)
    if scriptRuns.count <= 1 {
      let script = scriptRuns.first?.script ?? .latin
      return shapeScriptSlice(
        text: request.text,
        script: script,
        baseClusterOffset: request.baseClusterOffset,
        direction: request.direction,
        fontSize: request.fontSize,
        letterSpacing: request.letterSpacing,
        spanIndex: request.spanIndex,
        face: face,
        tables: tables
      )
    }

    var allGlyphs: [ShapedGlyph] = []
    allGlyphs.reserveCapacity(request.text.unicodeScalars.count)
    let utf8 = request.text.utf8
    for run in scriptRuns {
      let startIdx = utf8.index(utf8.startIndex, offsetBy: run.byteRange.lowerBound)
      let endIdx = utf8.index(utf8.startIndex, offsetBy: run.byteRange.upperBound)
      let subText = String(request.text[startIdx..<endIdx])
      let shaped = shapeScriptSlice(
        text: subText,
        script: run.script,
        baseClusterOffset: request.baseClusterOffset + run.byteRange.lowerBound,
        direction: request.direction,
        fontSize: request.fontSize,
        letterSpacing: request.letterSpacing,
        spanIndex: request.spanIndex,
        face: face,
        tables: tables
      )
      allGlyphs.append(contentsOf: shaped)
    }
    return allGlyphs
  }

  private static func shapeScriptSlice(
    text: String,
    script: UnicodeScript,
    baseClusterOffset: Int,
    direction: TextDirection,
    fontSize: Float,
    letterSpacing: Float,
    spanIndex: Int,
    face: any FontFace,
    tables: OpenTypeLayoutTables
  ) -> [ShapedGlyph] {
    let (scalars, initialBuffer) = buildInitialBuffer(text: text, face: face)
    var buffer = initialBuffer
    guard !buffer.isEmpty else { return [] }

    let scriptTag = script.openTypeTag
    if let gsub = tables.gsub {
      applyGSUB(
        gsub,
        gdef: tables.gdef,
        scalars: scalars,
        script: script,
        scriptTag: scriptTag,
        buffer: &buffer
      )
    }

    for idx in 0..<buffer.count {
      buffer[idx].xAdvance = face.advanceWidth(for: buffer[idx].glyphID)
    }

    let appliedGPOSKern: Bool
    if let gpos = tables.gpos {
      appliedGPOSKern = applyGPOS(
        gpos,
        gdef: tables.gdef,
        scriptTag: scriptTag,
        direction: direction,
        buffer: &buffer
      )
    } else {
      appliedGPOSKern = false
    }

    if !appliedGPOSKern && buffer.count >= 2 {
      for idx in 0..<(buffer.count - 1) {
        let kern = face.kerning(left: buffer[idx].glyphID, right: buffer[idx + 1].glyphID)
        if kern.isFinite && kern != 0 {
          buffer[idx].xAdvance += kern
        }
      }
    }

    return finalizeGlyphs(
      buffer,
      baseClusterOffset: baseClusterOffset,
      fontSize: fontSize,
      letterSpacing: letterSpacing,
      spanIndex: spanIndex,
      face: face
    )
  }

  private static func buildInitialBuffer(
    text: String,
    face: any FontFace
  ) -> (scalars: [Unicode.Scalar], buffer: [BufferGlyph]) {
    var scalars: [Unicode.Scalar] = []
    scalars.reserveCapacity(text.unicodeScalars.count)
    var buffer: [BufferGlyph] = []
    buffer.reserveCapacity(text.unicodeScalars.count)
    var localByte = 0
    for scalar in text.unicodeScalars {
      let width = UTF8.width(scalar)
      scalars.append(scalar)
      buffer.append(
        BufferGlyph(
          glyphID: face.glyphID(for: scalar),
          cluster: localByte,
          byteLength: width,
          isWhitespace: PureSwiftShaperBackend.isWhitespaceScalar(scalar),
          joiningForm: .none,
          xAdvance: 0,
          yAdvance: 0,
          xOffset: 0,
          yOffset: 0
        )
      )
      localByte += width
    }
    return (scalars, buffer)
  }

  private static func finalizeGlyphs(
    _ buffer: [BufferGlyph],
    baseClusterOffset: Int,
    fontSize: Float,
    letterSpacing: Float,
    spanIndex: Int,
    face: any FontFace
  ) -> [ShapedGlyph] {
    let scale = face.metrics.scale(forFontSize: fontSize)
    let safeLS = letterSpacing.isFinite ? letterSpacing : 0.0
    var out: [ShapedGlyph] = []
    out.reserveCapacity(buffer.count)
    for g in buffer {
      let byteLen = UInt8(min(max(g.byteLength, 0), 255))
      let spacing: Float = (g.xAdvance > 0 && byteLen > 0) ? safeLS : 0.0
      let rawXAdv = g.xAdvance * scale + spacing
      let rawYAdv = g.yAdvance * scale
      let rawXOff = g.xOffset * scale
      let rawYOff = g.yOffset * scale
      out.append(
        ShapedGlyph(
          glyphID: g.glyphID,
          cluster: baseClusterOffset + g.cluster,
          byteLength: byteLen,
          xAdvance: rawXAdv.isFinite ? rawXAdv : 0.0,
          yAdvance: rawYAdv.isFinite ? rawYAdv : 0.0,
          xOffset: rawXOff.isFinite ? rawXOff : 0.0,
          yOffset: rawYOff.isFinite ? rawYOff : 0.0,
          isWhitespace: g.isWhitespace,
          isLineBreak: false,
          spanIndex: spanIndex,
          faceID: face.faceID
        )
      )
    }
    return out
  }

  internal static func nextNonIgnored(
    in buffer: [BufferGlyph],
    after idx: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?
  ) -> Int? {
    var cursor = idx + 1
    while cursor < buffer.count {
      if let gdef,
        gdef.shouldIgnore(
          glyphID: buffer[cursor].glyphID, lookupFlag: flag, markFilteringSet: filterSet
        )
      {
        cursor += 1
        continue
      }
      return cursor
    }
    return nil
  }

  internal static func prevNonIgnored(
    in buffer: [BufferGlyph],
    before idx: Int,
    flag: UInt16,
    filterSet: UInt16?,
    gdef: OpenTypeGDEF?
  ) -> Int? {
    var cursor = idx - 1
    while cursor >= 0 {
      if let gdef,
        gdef.shouldIgnore(
          glyphID: buffer[cursor].glyphID, lookupFlag: flag, markFilteringSet: filterSet
        )
      {
        cursor -= 1
        continue
      }
      return cursor
    }
    return nil
  }
}
