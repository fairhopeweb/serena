import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaText

internal struct PreviousTextTransitionState {
  var text: String
  var style: TextStyle
  var spans: [TextSpan]
  var wrapWidth: Float
  var scale: Float
  var layout: TextLayout
  var generation: UInt64
  var activeOldText: String?
  var activeOldStyle: TextStyle?
  var activeOldLayout: TextLayout?
  var activeMode: TextContentTransitionMode
  var activeEndTimestamp: Double
}

internal struct GraphemeSlot {
  let character: Character
  let byteRange: Range<Int>
}

extension AppTextEmitter {
  internal func resolveTextContentTransition(
    for node: NodeDescriptor,
    rect: LayoutRect,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    commitTimestamp: Double,
    payloadIndex: Int,
    newInstances: [GPUInstance],
    imageManager: AppImageManager,
    into builder: inout CommitBuilderState
  ) -> (payload: NumericTextTransitionPayload?, generation: UInt64) {
    let mode = node.textContentTransition
    guard mode != .none, let (text, textStyle) = node.text else {
      previousTextTransitionByNodeID.removeValue(forKey: node.id)
      return (nil, 0)
    }

    let wrapWidth = Self.computeTextWrapWidth(node: node, rect: rect)
    let newLayout = textSystem.layout(
      text: text, spans: node.textSpans, style: textStyle, maxWidth: wrapWidth
    )

    guard var prev = previousTextTransitionByNodeID[node.id] else {
      previousTextTransitionByNodeID[node.id] = PreviousTextTransitionState(
        text: text, style: textStyle, spans: node.textSpans, wrapWidth: wrapWidth,
        scale: scale, layout: newLayout, generation: 0,
        activeOldText: nil, activeOldStyle: nil, activeOldLayout: nil,
        activeMode: mode, activeEndTimestamp: -.infinity
      )
      return (nil, 0)
    }

    if prev.text.utf8.elementsEqual(text.utf8) {
      return resolveUnchangedTextTransition(
        nodeID: node.id, prev: &prev, mode: mode, text: text, style: textStyle,
        spans: node.textSpans, wrapWidth: wrapWidth, scale: scale,
        glyphRenderMode: glyphRenderMode, commitTimestamp: commitTimestamp, layout: newLayout,
        payloadIndex: payloadIndex, newInstances: newInstances,
        imageManager: imageManager, into: &builder
      )
    }

    let nextGen = prev.generation &+ 1
    let payload = buildTransitionPayload(
      generation: nextGen, mode: mode, oldText: prev.text, oldStyle: prev.style,
      oldLayout: prev.layout, newText: text, newStyle: textStyle, newLayout: newLayout,
      scale: scale, glyphRenderMode: glyphRenderMode, payloadIndex: payloadIndex,
      newInstances: newInstances, imageManager: imageManager, into: &builder
    )
    let window = Self.estimatedTransitionWindow(for: node.motionSpec)
    let hasActive = window > 0.0
    previousTextTransitionByNodeID[node.id] = PreviousTextTransitionState(
      text: text, style: textStyle, spans: node.textSpans, wrapWidth: wrapWidth,
      scale: scale, layout: newLayout, generation: nextGen,
      activeOldText: hasActive ? prev.text : nil,
      activeOldStyle: hasActive ? prev.style : nil,
      activeOldLayout: hasActive ? prev.layout : nil,
      activeMode: mode,
      activeEndTimestamp: hasActive ? (commitTimestamp + window) : -.infinity
    )
    return (payload, nextGen)
  }

  private func resolveUnchangedTextTransition(
    nodeID: NodeID,
    prev: inout PreviousTextTransitionState,
    mode: TextContentTransitionMode,
    text: String,
    style: TextStyle,
    spans: [TextSpan],
    wrapWidth: Float,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    commitTimestamp: Double,
    layout: TextLayout,
    payloadIndex: Int,
    newInstances: [GPUInstance],
    imageManager: AppImageManager,
    into builder: inout CommitBuilderState
  ) -> (payload: NumericTextTransitionPayload?, generation: UInt64) {
    let geometryOrStyleChanged =
      prev.style != style || prev.spans != spans || prev.activeMode != mode
      || abs(prev.wrapWidth - wrapWidth) > 0.01 || abs(prev.scale - scale) > 0.001
    if geometryOrStyleChanged || commitTimestamp >= prev.activeEndTimestamp {
      prev.activeOldText = nil
      prev.activeOldStyle = nil
      prev.activeOldLayout = nil
      prev.activeEndTimestamp = -.infinity
    }
    prev.style = style
    prev.spans = spans
    prev.wrapWidth = wrapWidth
    prev.scale = scale
    prev.layout = layout
    prev.activeMode = mode
    previousTextTransitionByNodeID[nodeID] = prev

    guard let oldText = prev.activeOldText,
      let oldStyle = prev.activeOldStyle,
      let oldLayout = prev.activeOldLayout
    else {
      return (nil, prev.generation)
    }
    let payload = buildTransitionPayload(
      generation: prev.generation, mode: mode, oldText: oldText, oldStyle: oldStyle,
      oldLayout: oldLayout, newText: text, newStyle: style, newLayout: layout,
      scale: scale, glyphRenderMode: glyphRenderMode, payloadIndex: payloadIndex,
      newInstances: newInstances, imageManager: imageManager, into: &builder
    )
    return (payload, prev.generation)
  }

  private func buildTransitionPayload(
    generation: UInt64,
    mode: TextContentTransitionMode,
    oldText: String,
    oldStyle: TextStyle,
    oldLayout: TextLayout,
    newText: String,
    newStyle: TextStyle,
    newLayout: TextLayout,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    payloadIndex: Int,
    newInstances: [GPUInstance],
    imageManager: AppImageManager,
    into builder: inout CommitBuilderState
  ) -> NumericTextTransitionPayload? {
    let lineHeightPt = newLayout.lines.first?.lineHeight ?? max(newStyle.fontSize * 1.25, 12.0)
    let lineHeightPx = max(lineHeightPt * scale, 4.0)
    switch mode {
    case .none:
      return nil
    case .interpolate:
      let outgoing = emitTransitionLayout(
        oldLayout, style: oldStyle, scale: scale, glyphRenderMode: glyphRenderMode,
        payloadIndex: payloadIndex,
        makeTarget: { .textTransitionOutgoingColorGlyph(instanceIndex: $0) },
        imageManager: imageManager, into: &builder
      )
      return NumericTextTransitionPayload(
        generation: generation, mode: .interpolate, lineHeightPx: lineHeightPx,
        staticInstances: [], outgoingInstances: outgoing, incomingInstances: newInstances
      )
    case .numericTextUp, .numericTextDown:
      let (staticInsts, outgoingInsts, incomingInsts) = partitionNumericGlyphs(
        oldText: oldText, oldStyle: oldStyle, oldLayout: oldLayout,
        newText: newText, newStyle: newStyle, newLayout: newLayout,
        scale: scale, glyphRenderMode: glyphRenderMode, payloadIndex: payloadIndex,
        imageManager: imageManager, into: &builder
      )
      return NumericTextTransitionPayload(
        generation: generation, mode: mode, lineHeightPx: lineHeightPx,
        staticInstances: staticInsts, outgoingInstances: outgoingInsts,
        incomingInstances: incomingInsts
      )
    }
  }

  private func emitTransitionLayout(
    _ layout: TextLayout,
    style: TextStyle,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    payloadIndex: Int,
    makeTarget: (Int) -> CommitImageTarget,
    imageManager: AppImageManager,
    into builder: inout CommitBuilderState
  ) -> [GPUInstance] {
    var staged: [(image: NodeImage, allocation: ImageAtlasAllocation?)] = []
    let emitted = textSystem.emitInstances(
      for: layout, style: style, origin: .zero, mode: glyphRenderMode,
      clip: GPUInstance.noClip, deviceScale: scale,
      colorGlyphSink: { placement in
        guard let item = imageManager.stageColorGlyphInAtlas(placement) else { return nil }
        staged.append((item.image, item.allocation))
        return item.instance
      }
    )
    if !staged.isEmpty {
      _ = imageManager.recordStagedColorGlyphs(
        instances: emitted, staged: staged, payloadIndex: payloadIndex,
        makeTarget: makeTarget, into: &builder
      )
    }
    return emitted
  }

  private func partitionNumericGlyphs(
    oldText: String,
    oldStyle: TextStyle,
    oldLayout: TextLayout,
    newText: String,
    newStyle: TextStyle,
    newLayout: TextLayout,
    scale: Float,
    glyphRenderMode: GlyphRenderMode,
    payloadIndex: Int,
    imageManager: AppImageManager,
    into builder: inout CommitBuilderState
  ) -> (staticInsts: [GPUInstance], outgoingInsts: [GPUInstance], incomingInsts: [GPUInstance]) {
    let (unchangedOldBytes, unchangedNewBytes) = Self.alignNumericCharacters(
      oldText: oldText, oldLayout: oldLayout, newText: newText, newLayout: newLayout
    )
    let staticLayout = Self.filterLayout(newLayout, keeping: { unchangedNewBytes.contains($0) })
    let incomingLayout = Self.filterLayout(newLayout, keeping: { !unchangedNewBytes.contains($0) })
    let outgoingLayout = Self.filterLayout(oldLayout, keeping: { !unchangedOldBytes.contains($0) })

    let staticInsts = emitTransitionLayout(
      staticLayout, style: newStyle, scale: scale, glyphRenderMode: glyphRenderMode,
      payloadIndex: payloadIndex,
      makeTarget: { .textTransitionStaticColorGlyph(instanceIndex: $0) },
      imageManager: imageManager, into: &builder
    )
    let incomingInsts = emitTransitionLayout(
      incomingLayout, style: newStyle, scale: scale, glyphRenderMode: glyphRenderMode,
      payloadIndex: payloadIndex,
      makeTarget: { .textTransitionIncomingColorGlyph(instanceIndex: $0) },
      imageManager: imageManager, into: &builder
    )
    let outgoingInsts = emitTransitionLayout(
      outgoingLayout, style: oldStyle, scale: scale, glyphRenderMode: glyphRenderMode,
      payloadIndex: payloadIndex,
      makeTarget: { .textTransitionOutgoingColorGlyph(instanceIndex: $0) },
      imageManager: imageManager, into: &builder
    )
    return (staticInsts, outgoingInsts, incomingInsts)
  }

  private static func estimatedTransitionWindow(for spec: MotionAnimationSpec?) -> Double {
    guard let spec, !spec.curve.isInstant else { return 0.0 }
    let delay = max(spec.delay, 0.0)
    switch spec.curve {
    case .instant: return 0.0
    case .tween(let duration, _): return delay + max(duration, 0.0) + 0.05
    case .spring(let spring): return delay + max(spring.duration * 3.0, 1.5)
    case .decay: return delay + 1.5
    }
  }

  internal static func patchTransitionGlyph(
    _ transition: inout NumericTextTransitionPayload?,
    list keyPath: WritableKeyPath<NumericTextTransitionPayload, [GPUInstance]>,
    index: Int,
    page: Int,
    uv: SIMD4<Float>
  ) {
    guard var tt = transition, index < tt[keyPath: keyPath].count else { return }
    tt[keyPath: keyPath][index].params.x = Float(page)
    tt[keyPath: keyPath][index].uv = uv
    transition = tt
  }

  internal static func alignNumericCharacters(
    oldText: String,
    oldLayout: TextLayout,
    newText: String,
    newLayout: TextLayout
  ) -> (unchangedOldBytes: Set<Int>, unchangedNewBytes: Set<Int>) {
    let oldSlots = graphemeSlots(in: oldText)
    let newSlots = graphemeSlots(in: newText)
    var oldUnchanged: Set<Int> = []
    var newUnchanged: Set<Int> = []
    let oldXByCluster = glyphOriginXMap(for: oldLayout)
    let newXByCluster = glyphOriginXMap(for: newLayout)

    func markUnchanged(oldIdx: Int, newIdx: Int) {
      let oldRange = oldSlots[oldIdx].byteRange
      let newRange = newSlots[newIdx].byteRange
      if let ox = oldXByCluster[oldRange.lowerBound],
        let nx = newXByCluster[newRange.lowerBound],
        abs(ox - nx) > 0.75
      {
        return
      }
      for b in oldRange { oldUnchanged.insert(b) }
      for b in newRange { newUnchanged.insert(b) }
    }

    if oldSlots.count == newSlots.count {
      for i in 0..<oldSlots.count where oldSlots[i].character == newSlots[i].character {
        markUnchanged(oldIdx: i, newIdx: i)
      }
      return (oldUnchanged, newUnchanged)
    }

    var prefix = 0
    let minLen = min(oldSlots.count, newSlots.count)
    while prefix < minLen
      && !isASCIIOrUnicodeDigit(oldSlots[prefix].character)
      && oldSlots[prefix].character == newSlots[prefix].character
    {
      markUnchanged(oldIdx: prefix, newIdx: prefix)
      prefix += 1
    }
    var suffix = 0
    while suffix < (minLen - prefix) {
      let oi = oldSlots.count - 1 - suffix
      let ni = newSlots.count - 1 - suffix
      guard !isASCIIOrUnicodeDigit(oldSlots[oi].character),
        oldSlots[oi].character == newSlots[ni].character
      else {
        break
      }
      markUnchanged(oldIdx: oi, newIdx: ni)
      suffix += 1
    }
    let sharedInner = min(oldSlots.count - prefix - suffix, newSlots.count - prefix - suffix)
    for k in 0..<sharedInner {
      let oi = oldSlots.count - suffix - 1 - k
      let ni = newSlots.count - suffix - 1 - k
      if oldSlots[oi].character == newSlots[ni].character {
        markUnchanged(oldIdx: oi, newIdx: ni)
      }
    }
    return (oldUnchanged, newUnchanged)
  }

  private static func graphemeSlots(in text: String) -> [GraphemeSlot] {
    var slots: [GraphemeSlot] = []
    var idx = text.startIndex
    while idx < text.endIndex {
      let next = text.index(after: idx)
      slots.append(
        GraphemeSlot(
          character: text[idx],
          byteRange: text.utf8.distance(
            from: text.startIndex, to: idx)..<text.utf8.distance(from: text.startIndex, to: next)
        )
      )
      idx = next
    }
    return slots
  }

  private static func isASCIIOrUnicodeDigit(_ ch: Character) -> Bool {
    guard let first = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
    return first.value >= 48 && first.value <= 57
  }

  private static func glyphOriginXMap(for layout: TextLayout) -> [Int: Float] {
    var map: [Int: Float] = [:]
    for line in layout.lines {
      for glyph in line.glyphs where map[glyph.cluster] == nil {
        map[glyph.cluster] = glyph.x
      }
    }
    return map
  }

  private static func filterLayout(
    _ layout: TextLayout,
    keeping predicate: (Int) -> Bool
  ) -> TextLayout {
    var filteredLines: [TextLine] = []
    filteredLines.reserveCapacity(layout.lines.count)
    for line in layout.lines {
      let kept = line.glyphs.filter { predicate($0.cluster) }
      guard !kept.isEmpty else { continue }
      filteredLines.append(
        TextLine(
          glyphs: kept, byteRange: line.byteRange, width: line.width,
          ascent: line.ascent, descent: line.descent, lineHeight: line.lineHeight,
          baselineY: line.baselineY, wasTruncated: line.wasTruncated, originX: line.originX
        )
      )
    }
    return TextLayout(
      lines: filteredLines, width: layout.width, height: layout.height,
      baseDirection: layout.baseDirection, wasTruncated: layout.wasTruncated,
      utf8ByteCount: layout.utf8ByteCount
    )
  }
}
