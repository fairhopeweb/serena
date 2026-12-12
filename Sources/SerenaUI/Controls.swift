private import SerenaA11y
public import SerenaCore
private import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - Slider

/// Interactive continuous or stepped horizontal slider generic over any `BinaryFloatingPoint`,
/// supporting optional `label`, `minimumValueLabel`/`maximumValueLabel`, visual tick marks,
/// `onEditingChanged` drag lifecycle, keyboard/semantic adjustment, and lock-free `Live<Float>`.
public struct Slider<Label: View, ValueLabel: View>: View {
  private let doubleBinding: Binding<Double>
  internal let bounds: ClosedRange<Double>
  internal let step: Double?
  internal let ticks: [Double]
  internal let liveProgress: Live<Float>?
  internal let onEditingChanged: @AppActor (Bool) -> Void
  internal let labelView: Label
  internal let minimumValueLabel: ValueLabel
  internal let maximumValueLabel: ValueLabel
  private let inferredLabel: String?
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.controlSize) private var controlSize
  @Environment(\.isInForm) private var isInForm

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
    let trackH: Float =
      switch controlSize {
      case .mini: 16
      case .small: 18
      case .regular: 24
      case .large: 28
      }
    let barH: Float =
      switch controlSize {
      case .mini: 3
      case .small, .regular: 4
      case .large: 5
      }
    let thumbD = trackH * 0.72
    let activeColor = disabled ? theme.palette.foregroundSubtle : theme.palette.accent
    let horizontalFormRow = isInForm && Label.self != EmptyView.self

    let content: AnyView
    if horizontalFormRow {
      let trackSection = trackWithOptionalValueLabels(
        trackH: trackH, barH: barH, thumbD: thumbD, frac: frac, activeColor: activeColor
      )
      .frame(width: 180)
      .flexShrink(0)
      .updatingStyle { patch in
        if !disabled { attachPointerInteraction(binding: binding, to: &patch) }
      }
      content = AnyView(
        HStack(alignment: .center, spacing: theme.spacing.sm) {
          labelView
            .foregroundStyle(disabled ? theme.palette.foregroundSubtle : theme.palette.foreground)
          Spacer()
          trackSection
        }
        .fillCrossAxis()
      )
    } else {
      content = AnyView(
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
          if Label.self != EmptyView.self {
            labelView
              .font(theme.typography.callout)
              .foregroundStyle(
                disabled ? theme.palette.foregroundSubtle : theme.palette.foreground
              )
          }
          trackWithOptionalValueLabels(
            trackH: trackH, barH: barH, thumbD: thumbD, frac: frac, activeColor: activeColor
          )
        }
        .frame(minWidth: 160)
      )
    }

    return
      content
      .controlSemantics(
        role: .slider,
        label: inferredLabel,
        value: ControlMath.formatNumber(current),
        disabled: disabled,
        focusable: !disabled
      )
      .updatingStyle { patch in
        guard !disabled else { return }
        if !horizontalFormRow {
          attachPointerInteraction(binding: binding, to: &patch)
        }
        attachKeyboardInteractions(binding: binding, to: &patch)
      }
  }

  @AppActor
  private func trackWithOptionalValueLabels(
    trackH: Float,
    barH: Float,
    thumbD: Float,
    frac: Float,
    activeColor: Color
  ) -> some View {
    Group {
      if ValueLabel.self != EmptyView.self {
        HStack(alignment: .center, spacing: theme.spacing.sm) {
          minimumValueLabel.font(theme.typography.caption)
          trackBody(
            trackH: trackH, barH: barH, thumbD: thumbD, frac: frac, activeColor: activeColor
          )
          .flexGrow(1)
          maximumValueLabel.font(theme.typography.caption)
        }
        .fillCrossAxis()
      } else {
        trackBody(trackH: trackH, barH: barH, thumbD: thumbD, frac: frac, activeColor: activeColor)
      }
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
  private func attachPointerInteraction(binding: Binding<Double>, to patch: inout StylePatch) {
    let range = bounds
    let stepVal = step
    let live = liveProgress
    let editing = onEditingChanged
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
  }

  @AppActor
  private func attachKeyboardInteractions(binding: Binding<Double>, to patch: inout StylePatch) {
    let range = bounds
    let stepVal = step
    let live = liveProgress
    let delta = stepVal ?? ((range.upperBound - range.lowerBound) * 0.05)
    let publish: @AppActor (Double) -> Void = { raw in
      let next = ControlMath.clampAndSnap(raw, in: range, step: stepVal)
      binding.wrappedValue = next
      live?.set(ControlMath.fraction(for: next, in: range))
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
  internal let title: String
  internal let isOn: Binding<Bool>
  internal let isDisabled: Bool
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
    let s: Float =
      switch controlSize {
      case .mini: 14
      case .small: 16
      case .regular: 18
      case .large: 22
      }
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
