public import SerenaCore
public import SerenaUI

/// Share the same binding across plots to keep a scrubber and a selected domain in sync.
public struct ChartSelection<Value: ChartValue>: Sendable, Equatable {
  public var hover: Value?
  public var range: Value.SelectionRange?

  public init(hover: Value? = nil, range: Value.SelectionRange? = nil) {
    self.hover = hover
    self.range = range
  }
}

extension Chart {
  /// Hovering moves a shared scrubber. Drag in either direction to select a range,
  /// then click to clear it. Leaving the plot clears only the hover position.
  @AppActor
  public func chartXSelection<Value: ChartValue>(
    _ selection: Binding<ChartSelection<Value>>, color: Color = .blue
  ) -> some View {
    chartOverlay { proxy in
      let state = selection.wrappedValue
      Canvas { context, _ in
        proxy.drawSelection(state, color: color, in: &context)
      }
      .contentShape(Rectangle())
      .onContinuousHover { phase in
        let hover: Value?
        switch phase {
        case .active(let point):
          hover = proxy.sample(at: point)
        case .ended:
          hover = nil
        }
        if selection.wrappedValue.hover != hover { selection.wrappedValue.hover = hover }
      }
      .gesture(
        DragGesture(minimumDistance: 4)
          .onChanged { proxy.drag($0, selection: selection) }
          .onEnded { proxy.drag($0, selection: selection) }
      )
      .onTapGesture { selection.wrappedValue.range = nil }
      .focusable(state.range != nil)
      .accessibilityLabel("\(title) selection")
      .accessibilityValue(x.selectionDescription(state))
      .accessibilityHint(state.range == nil ? "" : "Activate to clear the selected range")
    }
  }
}

extension ChartAxis {
  @AppActor
  fileprivate func selectionDescription<Value: ChartValue>(
    _ state: ChartSelection<Value>
  ) -> String {
    if let range = state.range {
      let start = label(range.lowerBound.chartCoordinate)
      let end = label(range.upperBound.chartCoordinate)
      return start + " – " + end
    }
    return state.hover.map { label($0.chartCoordinate) } ?? ""
  }
}

extension ChartProxy {
  fileprivate func sample<Value: ChartValue>(at point: SIMD2<Float>) -> Value? {
    let local = point - plotFrame.origin
    guard (0...plotFrame.height).contains(local.y) else { return nil }
    return value(atX: local.x, as: Value.self)
  }

  @AppActor
  fileprivate func drag<Value: ChartValue>(
    _ gesture: DragGesture.Value, selection: Binding<ChartSelection<Value>>
  ) {
    let position = gesture.location.x - plotFrame.x
    guard let start: Value = sample(at: gesture.startLocation), position.isFinite,
      let end = value(atX: min(max(0, position), plotFrame.width), as: Value.self),
      let range = Value.SelectionRange(from: start, to: end, in: self)
    else { return }
    let hover: Value? = sample(at: gesture.location)
    let state = ChartSelection(hover: hover, range: range)
    if state != selection.wrappedValue { selection.wrappedValue = state }
  }

  fileprivate func drawSelection<Value: ChartValue>(
    _ state: ChartSelection<Value>, color: Color, in context: inout GraphicsContext
  ) {
    let frame = plotFrame
    if let range = state.range, let left = position(forX: range.lowerBound),
      let right = position(forX: range.upperBound)
    {
      let halfBand = x.bandCount.map { frame.width / Float($0) / 2 } ?? 0
      context.fillRect(
        SIMD2(frame.x + min(left, right) - halfBand, frame.y),
        size: SIMD2(abs(right - left) + 2 * halfBand, frame.height),
        color: color.scaledOpacity(by: 0.15))
    }
    if let value = state.hover, let dx = position(forX: value) {
      let px = frame.x + dx
      context.strokeLine(
        from: SIMD2(px, frame.y), to: SIMD2(px, frame.y + frame.height),
        width: 1, color: color)
    }
  }
}
