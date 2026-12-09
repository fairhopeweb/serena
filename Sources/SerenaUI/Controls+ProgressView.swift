private import SerenaA11y
internal import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - ProgressView

/// Generic determinate or self-animating indeterminate progress indicator honoring
/// `@Environment(\.progressViewStyle)` (`.automatic`, `.linear`, `.circular`, and custom styles).
public struct ProgressView<Label: View>: View {
  private enum Mode {
    case determinate(Float)
    case indeterminate(explicitPhase: Float?)
  }

  public let labelView: Label?
  private let inferredLabel: String?
  private let mode: Mode
  @Environment(\.theme) private var theme
  @Environment(\.controlSize) private var controlSize
  @Environment(\.progressViewStyle) private var progressViewStyle

  /// Self-animating indeterminate `ProgressView` without a label.
  public init(phase: Float? = nil) where Label == EmptyView {
    self.labelView = nil
    self.inferredLabel = nil
    self.mode = .indeterminate(explicitPhase: Self.sanitizePhase(phase))
  }

  /// Self-animating indeterminate `ProgressView` with a string title.
  public init(_ title: String, phase: Float? = nil) where Label == Text {
    self.labelView = Text(title)
    self.inferredLabel = title
    self.mode = .indeterminate(explicitPhase: Self.sanitizePhase(phase))
  }

  /// Self-animating indeterminate `ProgressView` with a custom `@ViewBuilder` label.
  public init(phase: Float? = nil, @ViewBuilder label: () -> Label) {
    let built = label()
    self.labelView = built
    self.inferredLabel = (built as? Text)?.content
    self.mode = .indeterminate(explicitPhase: Self.sanitizePhase(phase))
  }

  /// Determinate (or indeterminate when `value == nil`) `Double` progress indicator.
  public init(value: Double?, total: Double = 1.0) where Label == EmptyView {
    self.labelView = nil
    self.inferredLabel = nil
    if let value {
      self.mode = .determinate(ControlMath.progressFraction(value: value, total: total))
    } else {
      self.mode = .indeterminate(explicitPhase: nil)
    }
  }

  /// Determinate (or indeterminate when `value == nil`) `Double` progress indicator with title.
  public init(_ title: String, value: Double?, total: Double = 1.0) where Label == Text {
    self.labelView = Text(title)
    self.inferredLabel = title
    if let value {
      self.mode = .determinate(ControlMath.progressFraction(value: value, total: total))
    } else {
      self.mode = .indeterminate(explicitPhase: nil)
    }
  }

  /// Determinate (or indeterminate when `value == nil`) `Double` progress with a custom label.
  public init(value: Double?, total: Double = 1.0, @ViewBuilder label: () -> Label) {
    let built = label()
    self.labelView = built
    self.inferredLabel = (built as? Text)?.content
    if let value {
      self.mode = .determinate(ControlMath.progressFraction(value: value, total: total))
    } else {
      self.mode = .indeterminate(explicitPhase: nil)
    }
  }

  /// Convenience determinate `Float` progress indicator without a label.
  public init(value: Float, total: Float = 1.0) where Label == EmptyView {
    self.init(value: Double(value), total: Double(total))
  }

  /// Convenience determinate `Float` progress indicator with a string title.
  public init(_ title: String, value: Float, total: Float = 1.0) where Label == Text {
    self.init(title, value: Double(value), total: Double(total))
  }

  /// Convenience determinate `Float` progress indicator with a custom `@ViewBuilder` label.
  public init(value: Float, total: Float = 1.0, @ViewBuilder label: () -> Label) {
    self.init(value: Double(value), total: Double(total), label: label)
  }

  @AppActor
  public var body: some View {
    let fraction: Double?
    let semanticValue: String
    switch mode {
    case .determinate(let f):
      fraction = Double(f)
      semanticValue = "\(Int((f * 100.0).rounded()))%"
    case .indeterminate:
      fraction = nil
      semanticValue = "indeterminate"
    }

    let styledLabel: AnyView? = labelView.map { AnyView($0.font(theme.typography.callout)) }

    let content: AnyView
    switch progressViewStyle.builtInKind {
    case .automatic:
      switch mode {
      case .determinate(let frac):
        content = AnyView(linearDeterminateBody(frac: frac, label: styledLabel))
      case .indeterminate(let explicitPhase):
        content = AnyView(
          IndeterminateCircularBody(
            explicitPhase: explicitPhase,
            label: styledLabel
          )
        )
      }
    case .linear:
      switch mode {
      case .determinate(let frac):
        content = AnyView(linearDeterminateBody(frac: frac, label: styledLabel))
      case .indeterminate(let explicitPhase):
        content = AnyView(
          IndeterminateLinearBody(
            explicitPhase: explicitPhase,
            label: styledLabel
          )
        )
      }
    case .circular:
      switch mode {
      case .determinate(let frac):
        content = AnyView(circularDeterminateBody(frac: frac, label: styledLabel))
      case .indeterminate(let explicitPhase):
        content = AnyView(
          IndeterminateCircularBody(
            explicitPhase: explicitPhase,
            label: styledLabel
          )
        )
      }
    case nil:
      let config = ProgressViewStyleConfiguration(
        fractionCompleted: fraction,
        label: styledLabel
      )
      content = progressViewStyle.makeBody(configuration: config)
    }

    return content.controlSemantics(
      role: .generic,
      label: inferredLabel,
      value: semanticValue
    )
  }

  @AppActor
  private func linearDeterminateBody(frac: Float, label: AnyView?) -> some View {
    let h: Float =
      switch controlSize {
      case .mini: 3
      case .small: 4
      case .regular: 6
      case .large: 8
      }
    let activeColor = theme.palette.accent
    return VStack(alignment: .leading, spacing: theme.spacing.xs) {
      if let label { label }
      Box()
        .frame(width: .percent(1.0), height: .points(h))
        .background(theme.palette.controlTrack)
        .cornerRadius(h * 0.5)
        .clipped()
        .overlay(alignment: .leading) {
          if frac > 0 {
            Box()
              .frame(width: .percent(frac), height: .points(h))
              .background(activeColor)
              .cornerRadius(h * 0.5)
          }
        }
    }
    .frame(minWidth: 160)
  }

  @AppActor
  private func circularDeterminateBody(frac: Float, label: AnyView?) -> some View {
    let d: Float =
      switch controlSize {
      case .mini: 16
      case .small: 20
      case .regular: 26
      case .large: 36
      }
    let prims = Self.determinateRingPrimitives(
      diameter: d,
      fraction: frac,
      trackColor: theme.palette.controlTrack,
      fillColor: theme.palette.accent
    )
    return HStack(alignment: .center, spacing: theme.spacing.sm) {
      Box().frame(width: d, height: d).flexShrink(0).canvasPrimitives(prims)
      if let label { label }
    }
  }

  private static func sanitizePhase(_ phase: Float?) -> Float? {
    guard let phase else { return nil }
    let rem = phase.isFinite ? phase.truncatingRemainder(dividingBy: 1.0) : 0.0
    return rem.isFinite ? rem : 0.0
  }

  internal static func determinateRingPrimitives(
    diameter: Float,
    fraction: Float,
    trackColor: Color,
    fillColor: Color
  ) -> [CanvasPrimitive] {
    let stroke = max(diameter * 0.12, 2.0)
    let radius = max((diameter - stroke) * 0.5, 1.0)
    let center = SIMD2<Float>(diameter * 0.5, diameter * 0.5)
    var prims: [CanvasPrimitive] = [
      .circle(
        center: center,
        radius: radius,
        fill: .clear,
        borderColor: trackColor,
        borderWidth: stroke
      )
    ]
    let clamped = min(max(fraction, 0.0), 1.0)
    guard clamped > 0.001 else { return prims }
    let segments = max(Int((clamped * 24.0).rounded(.up)), 2)
    let startAngle: Float = -1.57079632679
    let sweep: Float = clamped * 6.28318530718
    for idx in 0..<segments {
      let a0 = startAngle + sweep * (Float(idx) / Float(segments))
      let a1 = startAngle + sweep * (Float(idx + 1) / Float(segments))
      let sc0 = ControlMath.sinCos(a0)
      let sc1 = ControlMath.sinCos(a1)
      let p0 = center + SIMD2(sc0.cos, sc0.sin) * radius
      let p1 = center + SIMD2(sc1.cos, sc1.sin) * radius
      prims.append(.line(from: p0, to: p1, width: stroke, color: fillColor))
    }
    return prims
  }

  internal static func spinnerPrimitives(
    diameter: Float,
    phase: Float,
    color: Color
  ) -> [CanvasPrimitive] {
    let c = SIMD2<Float>(diameter * 0.5, diameter * 0.5)
    return (0..<12).map { idx in
      let frac = Float(idx) / 12.0
      let sc = ControlMath.sinCos((phase + frac) * 6.28318530718)
      let dir = SIMD2<Float>(sc.cos, sc.sin)
      return .line(
        from: c + dir * (diameter * 0.24),
        to: c + dir * (diameter * 0.44),
        width: max(diameter * 0.09, 1.5),
        color: color.scaledOpacity(by: 0.2 + 0.8 * frac)
      )
    }
  }
}

// MARK: - Self-Animating Indeterminate Views (Off-@AppActor Live<T> Pulse)

private struct IndeterminateCircularBody: View {
  let explicitPhase: Float?
  let label: AnyView?
  @State private var pulseOpacity = Live<Float>(1.0)
  @Environment(\.theme) private var theme
  @Environment(\.controlSize) private var controlSize
  @Environment(\.reducedMotion) private var reducedMotion

  @AppActor
  var body: some View {
    let d: Float =
      switch controlSize {
      case .mini: 14
      case .small: 18
      case .regular: 22
      case .large: 28
      }
    let phase = explicitPhase ?? 0.0
    let prims = ProgressView<EmptyView>.spinnerPrimitives(
      diameter: d,
      phase: phase,
      color: theme.palette.accent
    )
    let live = pulseOpacity
    let shouldAnimate = explicitPhase == nil && !reducedMotion
    if !shouldAnimate {
      live.set(1.0)
    }
    return HStack(alignment: .center, spacing: theme.spacing.sm) {
      Box()
        .frame(width: d, height: d)
        .flexShrink(0)
        .canvasPrimitives(prims)
        .liveOpacity(live)
      if let label { label }
    }
    .task(id: shouldAnimate) {
      guard shouldAnimate else {
        live.set(1.0)
        return
      }
      await IndeterminateLiveDrivers.drivePulse(live: live)
    }
  }
}

private struct IndeterminateLinearBody: View {
  let explicitPhase: Float?
  let label: AnyView?
  @State private var slideOffset = Live<SIMD2<Float>>(.zero)
  @State private var pulseOpacity = Live<Float>(1.0)
  @Environment(\.theme) private var theme
  @Environment(\.controlSize) private var controlSize
  @Environment(\.reducedMotion) private var reducedMotion

  @AppActor
  var body: some View {
    let h: Float =
      switch controlSize {
      case .mini: 3
      case .small: 4
      case .regular: 6
      case .large: 8
      }
    let liveOffset = slideOffset
    let liveAlpha = pulseOpacity
    let shouldAnimate = explicitPhase == nil && !reducedMotion
    if !shouldAnimate {
      liveOffset.set(.zero)
      liveAlpha.set(1.0)
    }
    return VStack(alignment: .leading, spacing: theme.spacing.xs) {
      if let label { label }
      Box()
        .frame(width: .percent(1.0), height: .points(h))
        .background(theme.palette.controlTrack)
        .cornerRadius(h * 0.5)
        .clipped()
        .overlay(alignment: .leading) {
          Box()
            .frame(width: .percent(0.35), height: .points(h))
            .background(theme.palette.accent)
            .cornerRadius(h * 0.5)
            .liveOffset(liveOffset)
            .liveOpacity(liveAlpha)
        }
    }
    .frame(minWidth: 160)
    .task(id: shouldAnimate) {
      guard shouldAnimate else {
        liveOffset.set(.zero)
        liveAlpha.set(1.0)
        return
      }
      await IndeterminateLiveDrivers.driveLinearSweep(offset: liveOffset, opacity: liveAlpha)
    }
  }
}

private enum IndeterminateLiveDrivers {
  /// Drives a smooth breathing `Live<Float>` pulse off `@AppActor` without triggering view commits.
  @concurrent
  static func drivePulse(live: Live<Float>) async {
    let start = ContinuousClock.now
    while !Task.isCancelled {
      let elapsed = start.duration(to: .now)
      let seconds =
        Float(elapsed.components.seconds)
        + Float(elapsed.components.attoseconds) * 1e-18
      let wave = ControlMath.sinCos(seconds * 4.5).sin
      let alpha = 0.45 + 0.55 * (0.5 + 0.5 * wave)
      live.set(alpha)
      do {
        try await Task.sleep(for: .milliseconds(16))
      } catch {
        break
      }
    }
  }

  /// Drives a smooth horizontal sweep + pulse off `@AppActor` via lock-free `Live<T>` bindings.
  @concurrent
  static func driveLinearSweep(offset: Live<SIMD2<Float>>, opacity: Live<Float>) async {
    let start = ContinuousClock.now
    while !Task.isCancelled {
      let elapsed = start.duration(to: .now)
      let seconds =
        Float(elapsed.components.seconds)
        + Float(elapsed.components.attoseconds) * 1e-18
      let wave = 0.5 + 0.5 * ControlMath.sinCos(seconds * 3.2).sin
      offset.set(SIMD2(wave * 104.0, 0.0))
      opacity.set(0.65 + 0.35 * wave)
      do {
        try await Task.sleep(for: .milliseconds(16))
      } catch {
        break
      }
    }
  }
}
