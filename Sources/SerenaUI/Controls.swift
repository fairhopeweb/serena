private import SerenaA11y
public import SerenaCore
private import SerenaHost
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

// MARK: - Slider

/// Interactive continuous or stepped horizontal slider with pointer drag, keyboard, semantic
/// adjustment, and lock-free `Live<Float>` progress output.
public struct Slider: View {
  private enum Backing {
    case double(Binding<Double>)
    case float(Binding<Float>)
  }

  private let backing: Backing
  public let bounds: ClosedRange<Double>
  public let step: Double?
  public let label: String?
  public let liveProgress: Live<Float>?
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.controlSize) private var controlSize

  public init(
    value: Binding<Double>,
    in bounds: ClosedRange<Double> = 0...1,
    step: Double? = nil,
    label: String? = nil,
    liveProgress: Live<Float>? = nil
  ) {
    self.backing = .double(value)
    self.bounds = ControlMath.sanitizeBounds(bounds)
    self.step = ControlMath.sanitizeStep(step)
    self.label = label
    self.liveProgress = liveProgress
  }

  public init(
    value: Binding<Float>,
    in bounds: ClosedRange<Float> = 0...1,
    step: Float? = nil,
    label: String? = nil,
    liveProgress: Live<Float>? = nil
  ) {
    self.backing = .float(value)
    self.bounds = ControlMath.sanitizeBounds(Double(bounds.lowerBound)...Double(bounds.upperBound))
    self.step = ControlMath.sanitizeStep(step.map(Double.init))
    self.label = label
    self.liveProgress = liveProgress
  }

  @AppActor
  public var body: some View {
    let disabled = !isEnabled
    let binding: Binding<Double> =
      switch backing {
      case .double(let b): b
      case .float(let b):
        Binding(get: { Double(b.wrappedValue) }, set: { b.wrappedValue = Float($0) })
      }
    let current = ControlMath.clampAndSnap(binding.wrappedValue, in: bounds, step: step)
    let frac = ControlMath.fraction(for: current, in: bounds)
    liveProgress?.set(frac)
    let trackH: Float = controlSize == .small ? 18 : (controlSize == .large ? 28 : 24)
    let barH: Float = controlSize == .large ? 5 : 4
    let thumbD = trackH * 0.72
    let activeColor = disabled ? theme.palette.foregroundSubtle : theme.palette.accent

    return VStack(alignment: .stretch, spacing: theme.spacing.xs) {
      if let label {
        Text(label)
          .font(theme.typography.callout)
          .color(disabled ? theme.palette.foregroundSubtle : theme.palette.foreground)
      }
      Box()
        .frame(width: .percent(1.0), height: .points(trackH))
        .overlay(alignment: .leading) {
          Box()
            .frame(width: .percent(1.0), height: .points(barH))
            .fill(theme.palette.controlTrack)
            .cornerRadius(barH * 0.5)
            .overlay(alignment: .leading) {
              if frac > 0 {
                Box()
                  .frame(width: .percent(frac), height: .points(barH))
                  .fill(activeColor)
                  .cornerRadius(barH * 0.5)
              }
            }
        }
        .overlay(alignment: .leading) {
          HStack(alignment: .center, spacing: 0) {
            Box().flexGrow(frac)
            Box()
              .frame(width: thumbD, height: thumbD)
              .flexShrink(0)
              .fill(theme.palette.controlThumb)
              .border(theme.palette.borderStrong, width: 1)
              .cornerRadius(thumbD * 0.5)
            Box().flexGrow(max(1.0 - frac, 0.0))
          }
          .frame(width: .percent(1.0), height: .points(trackH))
        }
    }
    .frame(minWidth: 160)
    .controlSemantics(
      role: .slider,
      label: label,
      value: ControlMath.formatNumber(current),
      disabled: disabled,
      focusable: !disabled
    )
    .updatingStyle { patch in
      if !disabled { attachInteractions(binding: binding, to: &patch) }
    }
  }

  @AppActor
  private func attachInteractions(binding: Binding<Double>, to patch: inout StylePatch) {
    let range = bounds
    let stepVal = step
    let live = liveProgress
    let delta = stepVal ?? ((range.upperBound - range.lowerBound) * 0.05)

    let publish: @AppActor (Double) -> Void = { raw in
      let next = ControlMath.clampAndSnap(raw, in: range, step: stepVal)
      binding.wrappedValue = next
      live?.set(ControlMath.fraction(for: next, in: range))
    }
    patch.onPointer = { event, rect in
      guard event.phase == .down || event.phase == .moved else { return }
      if event.phase == .down && (event.button ?? .primary) != .primary { return }
      if event.phase == .moved, let btn = event.button, btn != .primary { return }
      guard rect.x.isFinite, rect.width.isFinite, rect.width > 0, event.position.x.isFinite else {
        return
      }
      let t = min(max(Double((event.position.x - rect.x) / rect.width), 0.0), 1.0)
      publish(range.lowerBound + t * (range.upperBound - range.lowerBound))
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
      Text(title).color(disabled ? theme.palette.foregroundSubtle : theme.palette.foreground)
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

/// Increment/decrement numeric control with bound-aware `-`/`+` buttons, semantic adjust, and
/// Up/Down keyboard stepping.
public struct Stepper: View {
  private enum Backing {
    case int(Binding<Int>, ClosedRange<Int>, Int)
    case double(Binding<Double>, ClosedRange<Double>, Double)
  }

  public let title: String
  private let backing: Backing
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(_ title: String, value: Binding<Int>, in bounds: ClosedRange<Int>, step: Int = 1) {
    self.title = title
    self.backing = .int(value, bounds, max(step, 1))
  }

  public init(
    _ title: String,
    value: Binding<Double>,
    in bounds: ClosedRange<Double>,
    step: Double = 1.0
  ) {
    self.title = title
    let b = ControlMath.sanitizeBounds(bounds)
    self.backing = .double(value, b, ControlMath.sanitizeStep(step) ?? 1.0)
  }

  @AppActor
  public var body: some View {
    let disabled = !isEnabled
    let (formatted, canDec, canInc, inc, dec) = evaluate(disabled: disabled)
    return HStack(alignment: .center, spacing: theme.spacing.sm) {
      Text(title).color(disabled ? theme.palette.foregroundSubtle : theme.palette.foreground)
      Text(formatted)
        .font(theme.typography.callout)
        .color(disabled ? theme.palette.foregroundSubtle : theme.palette.foregroundMuted)
      stepButton("-", enabled: canDec, theme: theme, action: dec)
      stepButton("+", enabled: canInc, theme: theme, action: inc)
    }
    .controlSemantics(
      role: .group,
      label: title,
      value: formatted,
      disabled: disabled,
      focusable: !disabled
    )
    .updatingStyle { patch in
      guard !disabled else { return }
      patch.onIncrement = inc
      patch.onDecrement = dec
      patch.onKeyDown = { key in
        switch key.code {
        case .arrowUp: inc()
        case .arrowDown: dec()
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
    Button(symbol, disabled: !enabled, action: action)
      .frame(width: 28, height: 28)
      .padding(0)
      .fill(enabled ? theme.palette.surfaceInteractive : theme.palette.surfaceSubtle)
      .foregroundColor(enabled ? theme.palette.foreground : theme.palette.foregroundSubtle)
      .border(theme.palette.border, width: 1)
      .cornerRadius(theme.radii.sm)
  }

  @AppActor
  private func evaluate(
    disabled: Bool
  ) -> (String, Bool, Bool, @AppActor () -> Void, @AppActor () -> Void) {
    switch backing {
    case .int(let binding, let b, let step):
      let cur = min(max(binding.wrappedValue, b.lowerBound), b.upperBound)
      let inc: @AppActor () -> Void = {
        let v = min(max(binding.wrappedValue, b.lowerBound), b.upperBound)
        let (s, ov) = v.addingReportingOverflow(step)
        binding.wrappedValue = ov ? b.upperBound : min(s, b.upperBound)
      }
      let dec: @AppActor () -> Void = {
        let v = min(max(binding.wrappedValue, b.lowerBound), b.upperBound)
        let (d, ov) = v.subtractingReportingOverflow(step)
        binding.wrappedValue = ov ? b.lowerBound : max(d, b.lowerBound)
      }
      return (
        String(cur), !disabled && cur > b.lowerBound, !disabled && cur < b.upperBound, inc, dec
      )
    case .double(let binding, let b, let step):
      let cur = ControlMath.clampAndSnap(binding.wrappedValue, in: b, step: nil)
      let eps = max(step * 1e-6, 1e-9)
      let adjust: @AppActor (Double) -> Void = { delta in
        let v = ControlMath.clampAndSnap(binding.wrappedValue, in: b, step: nil)
        binding.wrappedValue = ControlMath.clampAndSnap(v + delta, in: b, step: nil)
      }
      return (
        ControlMath.formatNumber(cur),
        !disabled && cur > b.lowerBound + eps,
        !disabled && cur < b.upperBound - eps,
        { adjust(step) },
        { adjust(-step) }
      )
    }
  }
}

// MARK: - Link & Label

/// Interactive hyperlink control with strict URL allowlist sanitization and `.link` role.
public struct Link: View {
  public let title: String
  public let destination: String
  public let onOpen: (@AppActor (String) -> Void)?
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(_ title: String, destination: String, onOpen: (@AppActor (String) -> Void)? = nil) {
    self.title = title
    self.destination = destination
    self.onOpen = onOpen
  }

  /// Validates and trims `raw`, permitting `https://`, `http://`, `mailto:`, and safe single-slash,
  /// relative, or fragment paths while rejecting dangerous schemes and control characters.
  public static func sanitizeURL(_ raw: String) -> String? {
    let bytes = Array(raw.utf8)
    var lo = 0
    var hi = bytes.count
    while lo < hi && bytes[lo] == 0x20 { lo += 1 }
    while hi > lo && bytes[hi - 1] == 0x20 { hi -= 1 }
    guard lo < hi else { return nil }
    let trimmed = String(decoding: bytes[lo..<hi], as: UTF8.self)
    for scalar in trimmed.unicodeScalars {
      let v = scalar.value
      if v <= 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) { return nil }
    }
    let lowered = trimmed.lowercased()
    if lowered.hasPrefix("//") || lowered.hasPrefix("/\\") || lowered.hasPrefix("\\") { return nil }
    let httpPrefix = lowered.hasPrefix("https://") ? 8 : (lowered.hasPrefix("http://") ? 7 : 0)
    if httpPrefix > 0 { return Self.hasValidAuthority(trimmed, after: httpPrefix) ? trimmed : nil }
    if lowered.hasPrefix("mailto:") { return trimmed.utf8.count > 7 ? trimmed : nil }
    if lowered.hasPrefix("/") || lowered.hasPrefix("./") || lowered.hasPrefix("../")
      || lowered.hasPrefix("#")
    {
      return trimmed
    }
    if let colon = lowered.firstIndex(of: ":") {
      let prefix = lowered[..<colon]
      if !prefix.contains("/") && !prefix.contains("?") && !prefix.contains("#") { return nil }
    }
    return trimmed
  }

  private static func hasValidAuthority(_ url: String, after prefixCount: Int) -> Bool {
    guard url.utf8.count > prefixCount else { return false }
    let rest = url[url.utf8.index(url.utf8.startIndex, offsetBy: prefixCount)...]
    let auth = rest[..<(rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex)]
    return auth.first.map { $0 != "@" && $0 != ":" && !auth.contains("\\") } ?? false
  }

  @AppActor
  public var body: some View {
    let enabled = isEnabled
    let safeURL = Self.sanitizeURL(destination)
    let open = onOpen
    let press: (@AppActor () -> Void)? =
      enabled ? safeURL.map { u in { @AppActor in open?(u) } } : nil
    return Text(title).underline(true)
      .color(enabled ? theme.palette.accent : theme.palette.foregroundSubtle)
      .controlSemantics(
        role: .link,
        label: title,
        value: safeURL,
        disabled: !enabled,
        focusable: enabled && safeURL != nil,
        onPress: press
      )
  }
}

/// Default pill badge icon view used by `Label(_:badge:)`.
public struct LabelBadgeView: View {
  public let badge: String
  @Environment(\.theme) private var theme
  public init(_ badge: String) { self.badge = badge }

  @AppActor
  public var body: some View {
    Text(badge)
      .font(theme.typography.caption)
      .weight(.semiBold)
      .color(theme.palette.accent)
      .padding(horizontal: 6, vertical: 2)
      .fill(theme.palette.accentSubtle)
      .cornerRadius(theme.radii.pill)
  }
}

/// Horizontal title + leading icon or badge composition control.
public struct Label<Icon: View>: View {
  public let title: String
  public let spacing: Float
  public let icon: Icon
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(_ title: String, spacing: Float = 6, @ViewBuilder icon: () -> Icon) {
    self.title = title
    self.spacing = spacing.isFinite ? max(spacing, 0) : 6
    self.icon = icon()
  }

  public init(_ title: String, badge: String, spacing: Float = 6) where Icon == LabelBadgeView {
    self.title = title
    self.spacing = spacing.isFinite ? max(spacing, 0) : 6
    self.icon = LabelBadgeView(badge)
  }

  @AppActor
  public var body: some View {
    HStack(alignment: .center, spacing: spacing) {
      icon
      Text(title).color(
        isEnabled ? theme.palette.foreground : theme.palette.foregroundSubtle
      )
    }
    .role(.group)
    .label(title)
  }
}

// MARK: - ProgressView

/// Determinate progress bar or indeterminate GPU radial spinner.
public struct ProgressView: View {
  private enum Mode {
    case determinate(Float)
    case indeterminate(Float)
  }

  public let label: String?
  private let mode: Mode
  @Environment(\.theme) private var theme
  @Environment(\.controlSize) private var controlSize

  public init(value: Double, total: Double = 1.0, label: String? = nil) {
    self.label = label
    self.mode = .determinate(ControlMath.progressFraction(value: value, total: total))
  }

  public init(_ label: String? = nil, phase: Float = 0.0) {
    let rem = phase.isFinite ? phase.truncatingRemainder(dividingBy: 1.0) : 0.0
    self.label = label
    self.mode = .indeterminate(rem.isFinite ? rem : 0.0)
  }

  @AppActor
  public var body: some View {
    switch mode {
    case .determinate(let frac):
      let h: Float = controlSize == .small ? 4 : (controlSize == .large ? 8 : 6)
      VStack(alignment: .stretch, spacing: theme.spacing.xs) {
        if let label { Text(label).font(theme.typography.callout) }
        Box()
          .frame(width: .percent(1.0), height: .points(h))
          .fill(theme.palette.controlTrack)
          .cornerRadius(h * 0.5)
          .clipped()
          .overlay(alignment: .leading) {
            if frac > 0 {
              Box()
                .frame(width: .percent(frac), height: .points(h))
                .fill(theme.palette.accent)
                .cornerRadius(h * 0.5)
            }
          }
      }
      .frame(minWidth: 160)
      .controlSemantics(role: .generic, label: label, value: "\(Int((frac * 100.0).rounded()))%")
    case .indeterminate(let phase):
      let d: Float = controlSize == .small ? 18 : (controlSize == .large ? 28 : 22)
      let prims = Self.spinnerPrimitives(diameter: d, phase: phase, color: theme.palette.accent)
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        Box().frame(width: d, height: d).flexShrink(0).canvasPrimitives(prims)
        if let label { Text(label).font(theme.typography.callout) }
      }
      .controlSemantics(role: .generic, label: label, value: "indeterminate")
    }
  }

  private static func spinnerPrimitives(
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
