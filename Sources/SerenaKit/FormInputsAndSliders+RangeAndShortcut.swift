private import SerenaA11y
public import SerenaCore
public import SerenaHost
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Active thumb identifier for `RangeSlider`.
@frozen
public enum RangeThumb: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case lower = 0
  case upper = 1
}

/// Pure non-crossing bounds, step-snapping, and thumb-selection math for `RangeSlider`.
public enum RangeSliderMath {
  /// Sanitizes `range` inside `bounds` enforcing `lower <= upper` and `upper - lower >= minSep`.
  public static func sanitize(
    _ range: ClosedRange<Double>,
    in bounds: ClosedRange<Double>,
    minSeparation: Double = 0.0,
    step: Double? = nil
  ) -> ClosedRange<Double> {
    let safeBounds = sanitizeBounds(bounds)
    let span = safeBounds.upperBound - safeBounds.lowerBound
    let minSep = (minSeparation.isFinite && minSeparation > 0) ? min(minSeparation, span) : 0.0
    var lo = snap(range.lowerBound, in: safeBounds, step: step)
    var hi = snap(range.upperBound, in: safeBounds, step: step)
    if lo > hi {
      let mid = (lo + hi) * 0.5
      lo = mid
      hi = mid
    }
    if hi - lo < minSep {
      hi = min(lo + minSep, safeBounds.upperBound)
      lo = max(hi - minSep, safeBounds.lowerBound)
    }
    return lo...max(lo, hi)
  }

  /// Updates the lower thumb without crossing `current.upperBound - minSeparation`.
  public static func updateLower(
    _ candidate: Double,
    current: ClosedRange<Double>,
    in bounds: ClosedRange<Double>,
    minSeparation: Double = 0.0,
    step: Double? = nil
  ) -> ClosedRange<Double> {
    let safeBounds = sanitizeBounds(bounds)
    let safeCurrent = sanitize(current, in: safeBounds, minSeparation: minSeparation, step: step)
    let minSep = (minSeparation.isFinite && minSeparation > 0) ? minSeparation : 0.0
    let maxLower = max(safeBounds.lowerBound, safeCurrent.upperBound - minSep)
    let snapped = snap(candidate, in: safeBounds, step: step)
    let nextLower = min(max(snapped, safeBounds.lowerBound), maxLower)
    return nextLower...safeCurrent.upperBound
  }

  /// Updates the upper thumb without crossing `current.lowerBound + minSeparation`.
  public static func updateUpper(
    _ candidate: Double,
    current: ClosedRange<Double>,
    in bounds: ClosedRange<Double>,
    minSeparation: Double = 0.0,
    step: Double? = nil
  ) -> ClosedRange<Double> {
    let safeBounds = sanitizeBounds(bounds)
    let safeCurrent = sanitize(current, in: safeBounds, minSeparation: minSeparation, step: step)
    let minSep = (minSeparation.isFinite && minSeparation > 0) ? minSeparation : 0.0
    let minUpper = min(safeBounds.upperBound, safeCurrent.lowerBound + minSep)
    let snapped = snap(candidate, in: safeBounds, step: step)
    let nextUpper = max(min(snapped, safeBounds.upperBound), minUpper)
    return safeCurrent.lowerBound...nextUpper
  }

  /// Selects the thumb closest to normalized pointer `fraction` in `[0, 1]`.
  public static func nearestThumb(
    for fraction: Double,
    current: ClosedRange<Double>,
    in bounds: ClosedRange<Double>
  ) -> RangeThumb {
    let loFrac = Self.fraction(for: current.lowerBound, in: bounds)
    let hiFrac = Self.fraction(for: current.upperBound, in: bounds)
    let dLo = abs(fraction - loFrac)
    let dHi = abs(fraction - hiFrac)
    if abs(dLo - dHi) < 1e-6 {
      return fraction >= hiFrac ? .upper : .lower
    }
    return dLo <= dHi ? .lower : .upper
  }

  /// Maps `value` into `[0, 1]` relative to `bounds`.
  public static func fraction(for value: Double, in bounds: ClosedRange<Double>) -> Double {
    let safe = sanitizeBounds(bounds)
    let span = safe.upperBound - safe.lowerBound
    guard span > 1e-12 && value.isFinite else { return 0.0 }
    return min(max((value - safe.lowerBound) / span, 0.0), 1.0)
  }

  private static func sanitizeBounds(_ bounds: ClosedRange<Double>) -> ClosedRange<Double> {
    let lo = bounds.lowerBound.isFinite ? bounds.lowerBound : 0.0
    let hi = bounds.upperBound.isFinite ? bounds.upperBound : max(lo, 1.0)
    return lo <= hi ? lo...hi : lo...(lo + 1.0)
  }

  private static func snap(_ value: Double, in bounds: ClosedRange<Double>, step: Double?) -> Double
  {
    let raw =
      value.isFinite ? min(max(value, bounds.lowerBound), bounds.upperBound) : bounds.lowerBound
    guard let step, step.isFinite, step > 0 else { return raw }
    let steps = ((raw - bounds.lowerBound) / step).rounded()
    return min(max(bounds.lowerBound + steps * step, bounds.lowerBound), bounds.upperBound)
  }
}

@AppActor
private final class RangeSliderInteraction {
  var draggingThumb: RangeThumb?
  var focusedThumb: RangeThumb = .lower
}

/// Interactive dual-thumb range slider enforcing `lower <= upper` and optional minimum separation
/// across pointer drags and keyboard adjustments.
public struct RangeSlider: View {
  public let label: String?
  public let range: Binding<ClosedRange<Double>>
  public let bounds: ClosedRange<Double>
  public let step: Double?
  public let minSeparation: Double
  public let keyPrefix: String?
  public let provenance: SourceProvenance
  @State private var interaction = RangeSliderInteraction()
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(
    _ label: String? = nil,
    range: Binding<ClosedRange<Double>>,
    in bounds: ClosedRange<Double> = 0.0...1.0,
    step: Double? = nil,
    minSeparation: Double = 0.0,
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = label
    self.range = range
    self.bounds = bounds
    self.step = step
    self.minSeparation = minSeparation
    self.keyPrefix = keyPrefix
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let prefix = keyPrefix ?? "rangeslider"
    let current = RangeSliderMath.sanitize(
      range.wrappedValue, in: bounds, minSeparation: minSeparation, step: step
    )
    let loFrac = Float(RangeSliderMath.fraction(for: current.lowerBound, in: bounds))
    let hiFrac = Float(RangeSliderMath.fraction(for: current.upperBound, in: bounds))
    let disabled = !isEnabled
    let state = interaction

    VStack(alignment: .leading, spacing: theme.spacing.xs) {
      if let label, !label.isEmpty {
        HStack(alignment: .center, spacing: theme.spacing.xs) {
          Text(label).font(theme.typography.callout)
          Spacer()
          let loStr = NumberFieldMath.format(current.lowerBound, precision: 2)
          let hiStr = NumberFieldMath.format(current.upperBound, precision: 2)
          Text("\(loStr) \u{2013} \(hiStr)")
            .font(theme.typography.caption)
            .foregroundStyle(theme.palette.foregroundMuted)
        }
      }
      trackView(loFrac: loFrac, hiFrac: hiFrac, disabled: disabled)
        .onPointerEvent { event, rect in
          guard !disabled else { return }
          handlePointer(event: event, rect: rect, state: state)
        }
    }
    .frame(minWidth: 160)
    .role(.slider)
    .accessibilityLabel(label ?? "Range Slider")
    .accessibilityValue("\(current.lowerBound) to \(current.upperBound)")
    .focusable(!disabled)
    .id(prefix)
    .onKeyDown { key in
      guard !disabled && key.isDown else { return false }
      return handleKey(key.code, state: state)
    }
  }

  @AppActor
  private func trackView(loFrac: Float, hiFrac: Float, disabled: Bool) -> some View {
    let activeColor = disabled ? theme.palette.foregroundSubtle : theme.palette.accent
    let spanFrac = max(hiFrac - loFrac, 0.0)
    let tailFrac = max(1.0 - hiFrac, 0.0)

    return Box()
      .frame(width: .percent(1.0), height: .points(22))
      .overlay(alignment: .leading) {
        HStack(alignment: .center, spacing: 0) {
          Box().frame(height: 4).flexGrow(loFrac).background(theme.palette.controlTrack)
          Box().frame(height: 4).flexGrow(spanFrac).background(activeColor)
          Box().frame(height: 4).flexGrow(tailFrac).background(theme.palette.controlTrack)
        }
        .frame(width: .percent(1.0), height: .points(4))
        .cornerRadius(2)
        .clipToBounds(true)
      }
      .overlay(alignment: .leading) {
        HStack(alignment: .center, spacing: 0) {
          Box().flexGrow(loFrac)
          thumbDot()
          Box().flexGrow(spanFrac)
          thumbDot()
          Box().flexGrow(tailFrac)
        }
        .frame(width: .percent(1.0), height: .points(22))
      }
  }

  @AppActor
  private func thumbDot() -> some View {
    Box()
      .frame(width: 16, height: 16)
      .flexShrink(0)
      .background(theme.palette.controlThumb)
      .border(theme.palette.borderStrong, width: 1.5)
      .cornerRadius(8)
  }

  @AppActor
  private func handlePointer(
    event: PointerEvent,
    rect: LayoutRect,
    state: RangeSliderInteraction
  ) {
    guard rect.width.isFinite, rect.width > 0, event.position.x.isFinite else { return }
    let frac = min(max(Double((event.position.x - rect.x) / rect.width), 0.0), 1.0)
    let candidate = bounds.lowerBound + frac * (bounds.upperBound - bounds.lowerBound)
    switch event.phase {
    case .down:
      guard (event.button ?? .primary) == .primary else { return }
      let thumb = RangeSliderMath.nearestThumb(
        for: frac, current: range.wrappedValue, in: bounds
      )
      state.draggingThumb = thumb
      state.focusedThumb = thumb
      applyThumb(thumb, candidate: candidate)
    case .moved:
      guard let thumb = state.draggingThumb else { return }
      applyThumb(thumb, candidate: candidate)
    case .up, .cancelled:
      state.draggingThumb = nil
    case .entered, .exited:
      break
    }
  }

  @AppActor
  private func handleKey(_ code: KeyCode, state: RangeSliderInteraction) -> Bool {
    let delta = step ?? ((bounds.upperBound - bounds.lowerBound) * 0.05)
    let cur = RangeSliderMath.sanitize(
      range.wrappedValue, in: bounds, minSeparation: minSeparation, step: step
    )
    switch code {
    case .tab:
      state.focusedThumb = state.focusedThumb == .lower ? .upper : .lower
      return true
    case .arrowRight, .arrowUp:
      let target = state.focusedThumb == .lower ? cur.lowerBound + delta : cur.upperBound + delta
      applyThumb(state.focusedThumb, candidate: target)
      return true
    case .arrowLeft, .arrowDown:
      let target = state.focusedThumb == .lower ? cur.lowerBound - delta : cur.upperBound - delta
      applyThumb(state.focusedThumb, candidate: target)
      return true
    default:
      return false
    }
  }

  @AppActor
  private func applyThumb(_ thumb: RangeThumb, candidate: Double) {
    switch thumb {
    case .lower:
      range.wrappedValue = RangeSliderMath.updateLower(
        candidate, current: range.wrappedValue, in: bounds,
        minSeparation: minSeparation, step: step
      )
    case .upper:
      range.wrappedValue = RangeSliderMath.updateUpper(
        candidate, current: range.wrappedValue, in: bounds,
        minSeparation: minSeparation, step: step
      )
    }
  }
}

/// Recorded keyboard shortcut specification combining a logical `KeyCode` and `KeyModifiers`.
@frozen
public struct ShortcutSpec: BitwiseCopyable, Sendable, Equatable, Hashable, CustomStringConvertible
{
  public let key: KeyCode
  public let modifiers: KeyModifiers

  public init(key: KeyCode, modifiers: KeyModifiers = []) {
    self.key = key
    self.modifiers = modifiers
  }

  /// Individual glyph badges representing the shortcut chord (e.g. `["⌘", "⇧", "K"]`).
  public var badgeTokens: [String] {
    var tokens: [String] = []
    if modifiers.contains(.control) { tokens.append("\u{2303}") }
    if modifiers.contains(.alt) { tokens.append("\u{2325}") }
    if modifiers.contains(.meta) { tokens.append("\u{2318}") }
    if modifiers.contains(.shift) { tokens.append("\u{21E7}") }
    tokens.append(Self.keyGlyph(for: key))
    return tokens
  }

  /// Compact glyph string (e.g. `"⌘⇧K"`).
  public var formattedGlyphs: String { badgeTokens.joined() }

  public var description: String { formattedGlyphs }

  /// Whether `key` is a function key (`F1`...`F12`) allowed without modifier keys.
  public static func isFunctionKey(_ key: KeyCode) -> Bool {
    switch key {
    case .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12: return true
    default: return false
    }
  }

  /// Maps a `KeyCode` to its human-readable keycap glyph.
  public static func keyGlyph(for key: KeyCode) -> String {
    switch key {
    case .a: return "A"
    case .b: return "B"
    case .c: return "C"
    case .d: return "D"
    case .e: return "E"
    case .f: return "F"
    case .g: return "G"
    case .h: return "H"
    case .i: return "I"
    case .j: return "J"
    case .k: return "K"
    case .l: return "L"
    case .m: return "M"
    case .n: return "N"
    case .o: return "O"
    case .p: return "P"
    case .q: return "Q"
    case .r: return "R"
    case .s: return "S"
    case .t: return "T"
    case .u: return "U"
    case .v: return "V"
    case .w: return "W"
    case .x: return "X"
    case .y: return "Y"
    case .z: return "Z"
    case .digit0: return "0"
    case .digit1: return "1"
    case .digit2: return "2"
    case .digit3: return "3"
    case .digit4: return "4"
    case .digit5: return "5"
    case .digit6: return "6"
    case .digit7: return "7"
    case .digit8: return "8"
    case .digit9: return "9"
    case .enter: return "\u{21A9}"
    case .escape: return "\u{238B}"
    case .tab: return "\u{21E5}"
    case .backspace: return "\u{232B}"
    case .delete: return "\u{2326}"
    case .space: return "\u{2423}"
    case .arrowUp: return "\u{2191}"
    case .arrowDown: return "\u{2193}"
    case .arrowLeft: return "\u{2190}"
    case .arrowRight: return "\u{2192}"
    case .home: return "\u{2196}"
    case .end: return "\u{2198}"
    case .pageUp: return "\u{21DE}"
    case .pageDown: return "\u{21DF}"
    case .f1: return "F1"
    case .f2: return "F2"
    case .f3: return "F3"
    case .f4: return "F4"
    case .f5: return "F5"
    case .f6: return "F6"
    case .f7: return "F7"
    case .f8: return "F8"
    case .f9: return "F9"
    case .f10: return "F10"
    case .f11: return "F11"
    case .f12: return "F12"
    case .unknown: return "?"
    }
  }
}

/// Interactive keyboard shortcut recorder capturing key+modifier chords, rendering formatted
/// keycap glyph badges, optional conflict warning badges, and a clear button.
public struct ShortcutRecorder: View {
  public let label: String
  public let shortcut: Binding<ShortcutSpec?>
  public let placeholder: String
  public let requireModifier: Bool
  public let conflictPredicate: (@Sendable (ShortcutSpec) -> String?)?
  public let keyPrefix: String?
  public let provenance: SourceProvenance
  @State private var isRecording: Bool = false
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(
    _ label: String = "Shortcut",
    shortcut: Binding<ShortcutSpec?>,
    placeholder: String = "Record shortcut",
    requireModifier: Bool = true,
    conflictPredicate: (@Sendable (ShortcutSpec) -> String?)? = nil,
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = label
    self.shortcut = shortcut
    self.placeholder = placeholder
    self.requireModifier = requireModifier
    self.conflictPredicate = conflictPredicate
    self.keyPrefix = keyPrefix
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let prefix = keyPrefix ?? "shortcut"
    let current = shortcut.wrappedValue
    let conflict = current.flatMap { conflictPredicate?($0) }
    let disabled = !isEnabled

    VStack(alignment: .leading, spacing: theme.spacing.xs) {
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        recorderPill(current: current, prefix: prefix, disabled: disabled)
        if current != nil && !disabled {
          Button("\u{00D7}") {
            shortcut.wrappedValue = nil
            isRecording = false
          }
          .accessibilityLabel("Clear shortcut")
          .id("\(prefix).clear")
        }
      }
      if let conflict, !conflict.isEmpty {
        Badge(conflict, variant: .danger)
          .id("\(prefix).conflict")
      }
    }
    .id(prefix)
  }

  @AppActor
  private func recorderPill(
    current: ShortcutSpec?,
    prefix: String,
    disabled: Bool
  ) -> some View {
    let borderColor: Color = isRecording ? theme.palette.focusRing : theme.palette.border
    let binding = shortcut
    let needsMod = requireModifier

    return HStack(alignment: .center, spacing: 4) {
      if isRecording {
        Text("Press shortcut\u{2026}")
          .font(theme.typography.callout)
          .foregroundStyle(theme.palette.accent)
      } else if let current {
        ForEach(Array(current.badgeTokens.enumerated()), id: \.offset) { pair in
          Badge(pair.element, variant: .neutral)
        }
      } else {
        Text(placeholder)
          .font(theme.typography.callout)
          .foregroundStyle(theme.palette.foregroundSubtle)
      }
    }
    .padding(horizontal: theme.spacing.sm, vertical: 6)
    .background(isRecording ? theme.palette.accentSubtle : theme.palette.surface)
    .border(borderColor, width: isRecording ? 2 : 1)
    .cornerRadius(theme.radii.md)
    .role(.button)
    .accessibilityLabel(label)
    .accessibilityValue(current?.formattedGlyphs ?? "None")
    .disabled(disabled)
    .focusable(!disabled)
    .id("\(prefix).record")
    .onPress {
      guard !disabled else { return }
      isRecording.toggle()
    }
    .onKeyDown { event in
      guard !disabled && isRecording && event.isDown else { return false }
      if event.code == .escape && event.modifiers.isEmpty {
        isRecording = false
        return true
      }
      if (event.code == .backspace || event.code == .delete) && event.modifiers.isEmpty {
        binding.wrappedValue = nil
        isRecording = false
        return true
      }
      guard event.code != .unknown else { return false }
      let relevantMods = event.modifiers.intersection([.control, .alt, .meta, .shift])
      if needsMod && relevantMods.isEmpty && !ShortcutSpec.isFunctionKey(event.code) {
        return false
      }
      binding.wrappedValue = ShortcutSpec(key: event.code, modifiers: relevantMods)
      isRecording = false
      return true
    }
  }
}
