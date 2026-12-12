private import SerenaA11y
private import SerenaCore
private import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - Stepper

/// Increment/decrement control generic over `Label` and any `Strideable` value (as well as
/// callback-driven `onIncrement`/`onDecrement` initializers), adapting automatically to macOS
/// `Form` rows with a compact vertical chevron stepper pill.
public struct Stepper<Label: View>: View {
  private typealias StepEvaluation = (
    formatted: String?,
    canDec: Bool,
    canInc: Bool,
    inc: @AppActor () -> Void,
    dec: @AppActor () -> Void
  )

  internal let labelView: Label
  private let inferredTitle: String?
  private let evaluator: @AppActor (Bool) -> StepEvaluation
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.isInForm) private var isInForm
  @Environment(\.controlSize) private var controlSize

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
    let row = HStack(alignment: .center, spacing: theme.spacing.sm) {
      labelView.foregroundStyle(
        disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
      )
      if isInForm {
        Spacer()
      }
      if let formatted = state.formatted {
        Text(formatted)
          .font(theme.typography.callout)
          .foregroundStyle(
            disabled ? theme.palette.foregroundSubtle : theme.palette.foregroundMuted
          )
      }
      if isInForm {
        formChevronPill(state: state, theme: theme)
      } else {
        stepButton("-", enabled: state.canDec, theme: theme, action: state.dec)
        stepButton("+", enabled: state.canInc, theme: theme, action: state.inc)
      }
    }
    return
      row
      .updatingStyle { patch in
        if isInForm {
          patch.layout.alignSelf = .stretch
          patch.assigned.insert(.alignSelf)
        }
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
  private func formChevronPill(state: StepEvaluation, theme: Theme) -> some View {
    let pillW: Float =
      switch controlSize {
      case .mini: 18
      case .small: 20
      case .regular: 22
      case .large: 26
      }
    let halfH: Float =
      switch controlSize {
      case .mini: 10
      case .small: 11
      case .regular: 12
      case .large: 14
      }
    return VStack(alignment: .center, spacing: 0) {
      chevronHalfButton(
        isUp: true,
        width: pillW,
        height: halfH,
        enabled: state.canInc,
        theme: theme,
        action: state.inc
      )
      Box()
        .frame(width: .percent(1.0), height: .points(1))
        .background(theme.palette.border)
        .flexShrink(0)
      chevronHalfButton(
        isUp: false,
        width: pillW,
        height: halfH,
        enabled: state.canDec,
        theme: theme,
        action: state.dec
      )
    }
    .background(theme.palette.surfaceInteractive)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.sm)
    .clipToBounds(true)
    .flexShrink(0)
  }

  @AppActor
  private func chevronHalfButton(
    isUp: Bool,
    width: Float,
    height: Float,
    enabled: Bool,
    theme: Theme,
    action: @escaping @AppActor () -> Void
  ) -> some View {
    let color = enabled ? theme.palette.foreground : theme.palette.foregroundSubtle
    let cx = width * 0.5
    let cy = height * 0.5
    let arm: Float = 3.2
    let dy: Float = isUp ? 1.5 : -1.5
    let prims: [CanvasPrimitive] = [
      .line(from: SIMD2(cx - arm, cy + dy), to: SIMD2(cx, cy - dy), width: 1.5, color: color),
      .line(from: SIMD2(cx, cy - dy), to: SIMD2(cx + arm, cy + dy), width: 1.5, color: color),
    ]
    return Box()
      .frame(width: width, height: height)
      .background(enabled ? theme.palette.surfaceInteractive : theme.palette.surfaceSubtle)
      .canvasPrimitives(prims)
      .controlSemantics(
        role: .button,
        label: isUp ? "Increment" : "Decrement",
        disabled: !enabled,
        focusable: false,
        onPress: enabled ? action : nil
      )
  }

  @AppActor
  private func stepButton(
    _ symbol: String,
    enabled: Bool,
    theme: Theme,
    action: @escaping @AppActor () -> Void
  ) -> some View {
    let side: Float =
      switch controlSize {
      case .mini: 22
      case .small: 24
      case .regular: 28
      case .large: 32
      }
    return Button(symbol, action: action)
      .buttonStyle(.plain)
      .disabled(!enabled)
      .padding(0)
      .frame(width: side, height: side)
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
