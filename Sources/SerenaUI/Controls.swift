private import SerenaA11y
public import SerenaCore
private import SerenaHost
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - Slider

/// Interactive continuous or stepped horizontal slider generic over any `BinaryFloatingPoint`,
/// supporting optional `label`, `minimumValueLabel`/`maximumValueLabel`, visual tick marks,
/// `onEditingChanged` drag lifecycle, keyboard/semantic adjustment, and lock-free `Live<Float>`.
public struct Slider<Label: View, ValueLabel: View>: View {
  private let doubleBinding: Binding<Double>
  public let bounds: ClosedRange<Double>
  public let step: Double?
  public let ticks: [Double]
  public let liveProgress: Live<Float>?
  public let onEditingChanged: @AppActor (Bool) -> Void
  public let labelView: Label
  public let minimumValueLabel: ValueLabel
  public let maximumValueLabel: ValueLabel
  private let inferredLabel: String?
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.controlSize) private var controlSize

  public init<V: BinaryFloatingPoint & Sendable>(
    value: Binding<V>,
    in bounds: ClosedRange<V> = 0...1,
    step: V.Stride? = nil,
    ticks: [V] = [],
    liveProgress: Live<Float>? = nil,
    onEditingChanged: @escaping @AppActor (Bool) -> Void = { _ in },
    @ViewBuilder label: () -> Label,
    @ViewBuilder minimumValueLabel: () -> ValueLabel,
    @ViewBuilder maximumValueLabel: () -> ValueLabel
  ) where V.Stride: BinaryFloatingPoint {
    let doubleBounds = ControlMath.sanitizeBounds(
      Double(bounds.lowerBound)...Double(bounds.upperBound)
    )
    self.doubleBinding = Binding<Double>(
      get: { Double(value.wrappedValue) },
      set: { value.wrappedValue = V($0) }
    )
    self.bounds = doubleBounds
    self.step = ControlMath.sanitizeStep(step.map { Double($0) })
    self.ticks = ticks.compactMap { raw in
      let d = Double(raw)
      return (d.isFinite && d >= doubleBounds.lowerBound && d <= doubleBounds.upperBound) ? d : nil
    }.sorted()
    self.liveProgress = liveProgress
    self.onEditingChanged = onEditingChanged
    let builtLabel = label()
    self.labelView = builtLabel
    self.inferredLabel = (builtLabel as? Text)?.content
    self.minimumValueLabel = minimumValueLabel()
    self.maximumValueLabel = maximumValueLabel()
  }

  public init<V: BinaryFloatingPoint & Sendable>(
    value: Binding<V>,
    in bounds: ClosedRange<V> = 0...1,
    step: V.Stride? = nil,
    ticks: [V] = [],
    liveProgress: Live<Float>? = nil,
    onEditingChanged: @escaping @AppActor (Bool) -> Void = { _ in },
    @ViewBuilder label: () -> Label
  ) where V.Stride: BinaryFloatingPoint, ValueLabel == EmptyView {
    self.init(
      value: value,
      in: bounds,
      step: step,
      ticks: ticks,
      liveProgress: liveProgress,
      onEditingChanged: onEditingChanged,
      label: label,
      minimumValueLabel: { EmptyView() },
      maximumValueLabel: { EmptyView() }
    )
  }

  public init<V: BinaryFloatingPoint & Sendable>(
    value: Binding<V>,
    in bounds: ClosedRange<V> = 0...1,
    step: V.Stride? = nil,
    ticks: [V] = [],
    liveProgress: Live<Float>? = nil,
    onEditingChanged: @escaping @AppActor (Bool) -> Void = { _ in }
  ) where V.Stride: BinaryFloatingPoint, Label == EmptyView, ValueLabel == EmptyView {
    self.init(
      value: value,
      in: bounds,
      step: step,
      ticks: ticks,
      liveProgress: liveProgress,
      onEditingChanged: onEditingChanged,
      label: { EmptyView() },
      minimumValueLabel: { EmptyView() },
      maximumValueLabel: { EmptyView() }
    )
  }

  @AppActor
  public var body: some View {
    let disabled = !isEnabled
    let binding = doubleBinding
    let current = ControlMath.clampAndSnap(binding.wrappedValue, in: bounds, step: step)
    let frac = ControlMath.fraction(for: current, in: bounds)
    liveProgress?.set(frac)
    let trackH: Float = controlSize == .small ? 18 : (controlSize == .large ? 28 : 24)
    let barH: Float = controlSize == .large ? 5 : 4
    let thumbD = trackH * 0.72
    let activeColor = disabled ? theme.palette.foregroundSubtle : theme.palette.accent

    return VStack(alignment: .leading, spacing: theme.spacing.xs) {
      if Label.self != EmptyView.self {
        labelView
          .font(theme.typography.callout)
          .foregroundStyle(disabled ? theme.palette.foregroundSubtle : theme.palette.foreground)
      }
      if ValueLabel.self != EmptyView.self {
        HStack(alignment: .center, spacing: theme.spacing.sm) {
          minimumValueLabel.font(theme.typography.caption)
          trackBody(
            trackH: trackH, barH: barH, thumbD: thumbD, frac: frac, activeColor: activeColor
          )
          .flexGrow(1)
          maximumValueLabel.font(theme.typography.caption)
        }
        .alignSelf(.stretch)
      } else {
        trackBody(trackH: trackH, barH: barH, thumbD: thumbD, frac: frac, activeColor: activeColor)
      }
    }
    .frame(minWidth: 160)
    .controlSemantics(
      role: .slider,
      label: inferredLabel,
      value: ControlMath.formatNumber(current),
      disabled: disabled,
      focusable: !disabled
    )
    .updatingStyle { patch in
      if !disabled { attachInteractions(binding: binding, to: &patch) }
    }
  }

  @AppActor
  private func trackBody(
    trackH: Float,
    barH: Float,
    thumbD: Float,
    frac: Float,
    activeColor: Color
  ) -> some View {
    let tickFractions = ticks.map { ControlMath.fraction(for: $0, in: bounds) }
    return Box()
      .frame(width: .percent(1.0), height: .points(trackH))
      .overlay(alignment: .leading) {
        Box()
          .frame(width: .percent(1.0), height: .points(barH))
          .background(theme.palette.controlTrack)
          .cornerRadius(barH * 0.5)
          .overlay(alignment: .leading) {
            if frac > 0 {
              Box()
                .frame(width: .percent(frac), height: .points(barH))
                .background(activeColor)
                .cornerRadius(barH * 0.5)
            }
          }
      }
      .overlay(alignment: .leading) {
        if !tickFractions.isEmpty {
          tickOverlay(fractions: tickFractions, trackH: trackH)
        }
      }
      .overlay(alignment: .leading) {
        HStack(alignment: .center, spacing: 0) {
          Box().flexGrow(frac)
          Box()
            .frame(width: thumbD, height: thumbD)
            .flexShrink(0)
            .background(theme.palette.controlThumb)
            .border(theme.palette.borderStrong, width: 1)
            .cornerRadius(thumbD * 0.5)
          Box().flexGrow(max(1.0 - frac, 0.0))
        }
        .frame(width: .percent(1.0), height: .points(trackH))
      }
  }

  @AppActor
  private func tickOverlay(fractions: [Float], trackH: Float) -> some View {
    let tickColor = theme.palette.borderStrong
    var segments: [(gap: Float, hasTick: Bool)] = []
    var prev: Float = 0.0
    for f in fractions {
      segments.append((gap: max(f - prev, 0.0), hasTick: true))
      prev = f
    }
    segments.append((gap: max(1.0 - prev, 0.0), hasTick: false))
    return HStack(alignment: .center, spacing: 0) {
      ForEach(Array(segments.enumerated()), id: \.offset) { pair in
        if pair.element.gap > 0 {
          Box().flexGrow(pair.element.gap)
        }
        if pair.element.hasTick {
          Box()
            .frame(width: 2, height: max(trackH * 0.42, 6))
            .flexShrink(0)
            .background(tickColor)
            .cornerRadius(1)
        }
      }
    }
    .frame(width: .percent(1.0), height: .points(trackH))
  }

  @AppActor
  private func attachInteractions(binding: Binding<Double>, to patch: inout StylePatch) {
    let range = bounds
    let stepVal = step
    let live = liveProgress
    let editing = onEditingChanged
    let delta = stepVal ?? ((range.upperBound - range.lowerBound) * 0.05)

    let publish: @AppActor (Double) -> Void = { raw in
      let next = ControlMath.clampAndSnap(raw, in: range, step: stepVal)
      binding.wrappedValue = next
      live?.set(ControlMath.fraction(for: next, in: range))
    }
    patch.onPointer = { event, rect in
      switch event.phase {
      case .down:
        guard (event.button ?? .primary) == .primary else { return }
        editing(true)
        guard rect.x.isFinite, rect.width.isFinite, rect.width > 0, event.position.x.isFinite else {
          return
        }
        let t = min(max(Double((event.position.x - rect.x) / rect.width), 0.0), 1.0)
        publish(range.lowerBound + t * (range.upperBound - range.lowerBound))
      case .moved:
        if let btn = event.button, btn != .primary { return }
        guard rect.x.isFinite, rect.width.isFinite, rect.width > 0, event.position.x.isFinite else {
          return
        }
        let t = min(max(Double((event.position.x - rect.x) / rect.width), 0.0), 1.0)
        publish(range.lowerBound + t * (range.upperBound - range.lowerBound))
      case .up, .cancelled:
        if event.phase == .up, let btn = event.button, btn != .primary { return }
        editing(false)
      case .entered, .exited:
        break
      }
    }
    patch.onIncrement = {
      publish(ControlMath.clampAndSnap(binding.wrappedValue, in: range, step: stepVal) + delta)
    }
    patch.onDecrement = {
      publish(ControlMath.clampAndSnap(binding.wrappedValue, in: range, step: stepVal) - delta)
    }
    patch.onKeyDown = { key in
      let cur = ControlMath.clampAndSnap(binding.wrappedValue, in: range, step: stepVal)
      switch key.code {
      case .arrowRight: publish(cur + delta)
      case .arrowLeft: publish(cur - delta)
      case .home: publish(range.lowerBound)
      case .end: publish(range.upperBound)
      default: return false
      }
      return true
    }
  }
}

// MARK: - Checkbox

/// Theme-driven binary checkbox with crisp GPU `CanvasPrimitive` checkmark segments.
public struct Checkbox: View {
  public let title: String
  public let isOn: Binding<Bool>
  public let isDisabled: Bool
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.controlSize) private var controlSize

  public init(_ title: String, isOn: Binding<Bool>, disabled: Bool = false) {
    self.title = title
    self.isOn = isOn
    self.isDisabled = disabled
  }

  @AppActor
  public var body: some View {
    let disabled = isDisabled || !isEnabled
    let checked = isOn.wrappedValue
    let s: Float = controlSize == .small ? 16 : (controlSize == .large ? 22 : 18)
    let fillColor: Color =
      checked
      ? (disabled ? theme.palette.foregroundSubtle : theme.palette.accent)
      : (disabled ? theme.palette.surfaceSubtle : theme.palette.surface)
    var prims: [CanvasPrimitive] = [
      .rect(
        origin: .zero,
        size: SIMD2(s, s),
        fill: fillColor,
        borderColor: checked ? fillColor : theme.palette.borderStrong,
        borderWidth: 1.5,
        cornerRadii: SIMD4(repeating: 4)
      )
    ]
    if checked {
      let sw = max(s * 0.12, 1.8)
      let p1 = SIMD2(s * 0.43, s * 0.72)
      let fg = theme.palette.foregroundOnAccent
      prims.append(.line(from: SIMD2(s * 0.24, s * 0.52), to: p1, width: sw, color: fg))
      prims.append(.line(from: p1, to: SIMD2(s * 0.78, s * 0.30), width: sw, color: fg))
    }
    let binding = isOn
    let pressAction: (@AppActor () -> Void)? =
      disabled ? nil : { @AppActor in binding.wrappedValue.toggle() }
    return HStack(alignment: .center, spacing: theme.spacing.sm) {
      Box().frame(width: s, height: s).flexShrink(0).canvasPrimitives(prims)
      Text(title).foregroundStyle(
        disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
      )
    }
    .controlSemantics(
      role: .checkbox,
      label: title,
      value: checked ? "checked" : "unchecked",
      checked: checked,
      disabled: disabled,
      focusable: !disabled,
      onPress: pressAction
    )
  }
}

// MARK: - Stepper

/// Increment/decrement control generic over `Label` and any `Strideable` value (as well as
/// callback-driven `onIncrement`/`onDecrement` initializers).
public struct Stepper<Label: View>: View {
  private typealias StepEvaluation = (
    formatted: String?,
    canDec: Bool,
    canInc: Bool,
    inc: @AppActor () -> Void,
    dec: @AppActor () -> Void
  )

  public let labelView: Label
  private let inferredTitle: String?
  private let evaluator: @AppActor (Bool) -> StepEvaluation
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init<V: Strideable & Sendable>(
    _ title: String,
    value: Binding<V>,
    in bounds: ClosedRange<V>,
    step: V.Stride = 1
  ) where Label == Text, V.Stride: Sendable {
    self.inferredTitle = title
    self.labelView = Text(title)
    self.evaluator = Self.makeStrideableEvaluator(value: value, bounds: bounds, step: step)
  }

  public init<V: Strideable & Sendable>(
    value: Binding<V>,
    in bounds: ClosedRange<V>,
    step: V.Stride = 1,
    @ViewBuilder label: () -> Label
  ) where V.Stride: Sendable {
    let built = label()
    self.inferredTitle = (built as? Text)?.content
    self.labelView = built
    self.evaluator = Self.makeStrideableEvaluator(value: value, bounds: bounds, step: step)
  }

  public init(
    onIncrement: (@AppActor () -> Void)?,
    onDecrement: (@AppActor () -> Void)?,
    @ViewBuilder label: () -> Label
  ) {
    let built = label()
    self.inferredTitle = (built as? Text)?.content
    self.labelView = built
    self.evaluator = { disabled in
      (
        formatted: nil,
        canDec: !disabled && onDecrement != nil,
        canInc: !disabled && onIncrement != nil,
        inc: { @AppActor in onIncrement?() },
        dec: { @AppActor in onDecrement?() }
      )
    }
  }

  public init(
    _ title: String,
    onIncrement: (@AppActor () -> Void)?,
    onDecrement: (@AppActor () -> Void)?
  ) where Label == Text {
    self.init(onIncrement: onIncrement, onDecrement: onDecrement) { Text(title) }
  }

  @AppActor
  public var body: some View {
    let disabled = !isEnabled
    let state = evaluator(disabled)
    return HStack(alignment: .center, spacing: theme.spacing.sm) {
      labelView.foregroundStyle(
        disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
      )
      if let formatted = state.formatted {
        Text(formatted)
          .font(theme.typography.callout)
          .foregroundStyle(
            disabled ? theme.palette.foregroundSubtle : theme.palette.foregroundMuted
          )
      }
      stepButton("-", enabled: state.canDec, theme: theme, action: state.dec)
      stepButton("+", enabled: state.canInc, theme: theme, action: state.inc)
    }
    .controlSemantics(
      role: .group,
      label: inferredTitle,
      value: state.formatted,
      disabled: disabled,
      focusable: !disabled
    )
    .updatingStyle { patch in
      guard !disabled else { return }
      patch.onIncrement = state.inc
      patch.onDecrement = state.dec
      patch.onKeyDown = { key in
        switch key.code {
        case .arrowUp: state.inc()
        case .arrowDown: state.dec()
        default: return false
        }
        return true
      }
    }
  }

  @AppActor
  private func stepButton(
    _ symbol: String,
    enabled: Bool,
    theme: Theme,
    action: @escaping @AppActor () -> Void
  ) -> some View {
    Button(symbol, action: action)
      .buttonStyle(.plain)
      .disabled(!enabled)
      .padding(0)
      .frame(width: 28, height: 28)
      .background(enabled ? theme.palette.surfaceInteractive : theme.palette.surfaceSubtle)
      .foregroundStyle(enabled ? theme.palette.foreground : theme.palette.foregroundSubtle)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.sm)
  }

  private static func makeStrideableEvaluator<V: Strideable & Sendable>(
    value: Binding<V>,
    bounds: ClosedRange<V>,
    step: V.Stride
  ) -> @AppActor (Bool) -> StepEvaluation where V.Stride: Sendable {
    if let dBinding = value as? Binding<Double>, let dBounds = bounds as? ClosedRange<Double>,
      let dStep = step as? Double
    {
      let safeBounds = ControlMath.sanitizeBounds(dBounds)
      let safeStep = ControlMath.sanitizeStep(dStep) ?? 1.0
      return makeFloatingEvaluator(binding: dBinding, bounds: safeBounds, step: safeStep)
    }
    if let fBinding = value as? Binding<Float>, let fBounds = bounds as? ClosedRange<Float>,
      let fStep = step as? Float
    {
      let safeBounds = ControlMath.sanitizeBounds(
        Double(fBounds.lowerBound)...Double(fBounds.upperBound)
      )
      let safeStep = ControlMath.sanitizeStep(Double(fStep)) ?? 1.0
      let proxy = Binding<Double>(
        get: { Double(fBinding.wrappedValue) },
        set: { fBinding.wrappedValue = Float($0) }
      )
      return makeFloatingEvaluator(binding: proxy, bounds: safeBounds, step: safeStep)
    }
    let safeStep: V.Stride = step > 0 ? step : 1
    return { disabled in
      let cur = min(max(value.wrappedValue, bounds.lowerBound), bounds.upperBound)
      let inc: @AppActor () -> Void = {
        let v = min(max(value.wrappedValue, bounds.lowerBound), bounds.upperBound)
        if v.distance(to: bounds.upperBound) <= safeStep {
          value.wrappedValue = bounds.upperBound
        } else {
          value.wrappedValue = v.advanced(by: safeStep)
        }
      }
      let dec: @AppActor () -> Void = {
        let v = min(max(value.wrappedValue, bounds.lowerBound), bounds.upperBound)
        if bounds.lowerBound.distance(to: v) <= safeStep {
          value.wrappedValue = bounds.lowerBound
        } else {
          value.wrappedValue = v.advanced(by: -safeStep)
        }
      }
      return (
        formatted: String(describing: cur),
        canDec: !disabled && cur > bounds.lowerBound,
        canInc: !disabled && cur < bounds.upperBound,
        inc: inc,
        dec: dec
      )
    }
  }

  private static func makeFloatingEvaluator(
    binding: Binding<Double>,
    bounds: ClosedRange<Double>,
    step: Double
  ) -> @AppActor (Bool) -> StepEvaluation {
    return { disabled in
      let cur = ControlMath.clampAndSnap(binding.wrappedValue, in: bounds, step: nil)
      let eps = max(step * 1e-6, 1e-9)
      let adjust: @AppActor (Double) -> Void = { delta in
        let v = ControlMath.clampAndSnap(binding.wrappedValue, in: bounds, step: nil)
        binding.wrappedValue = ControlMath.clampAndSnap(v + delta, in: bounds, step: nil)
      }
      return (
        formatted: ControlMath.formatNumber(cur),
        canDec: !disabled && cur > bounds.lowerBound + eps,
        canInc: !disabled && cur < bounds.upperBound - eps,
        inc: { adjust(step) },
        dec: { adjust(-step) }
      )
    }
  }
}
