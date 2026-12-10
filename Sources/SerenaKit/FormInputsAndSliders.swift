private import SerenaA11y
public import SerenaCore
private import SerenaHost
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Single selectable option entry displayed inside a `Combobox`.
public struct ComboboxOption<Value: Hashable & Sendable>: Identifiable, Sendable, Equatable {
  public let id: Value
  public let label: String
  public let detail: String?
  public let isDisabled: Bool

  public init(
    id: Value,
    label: String,
    detail: String? = nil,
    isDisabled: Bool = false
  ) {
    self.id = id
    self.label = label
    self.detail = detail
    self.isDisabled = isDisabled
  }
}

/// Pure filtering and highlight-index navigation helpers for `Combobox`.
public enum ComboboxFilter {
  /// Filters `options` by case-insensitive ASCII substring match against `label` and `detail`.
  public static func filter<Value: Hashable & Sendable>(
    _ options: [ComboboxOption<Value>],
    query: String
  ) -> [ComboboxOption<Value>] {
    let trimmed = query.trimmingASCIIWhitespace().lowercasedASCII()
    guard !trimmed.isEmpty else { return options }
    return options.filter { opt in
      if opt.label.lowercasedASCII().contains(trimmed) { return true }
      if let detail = opt.detail, detail.lowercasedASCII().contains(trimmed) { return true }
      return false
    }
  }

  /// Advances `currentIndex` by `step` (`+1` / `-1`) skipping disabled options with wraparound.
  public static func nextSelectableIndex<Value: Hashable & Sendable>(
    in options: [ComboboxOption<Value>],
    from currentIndex: Int?,
    step: Int
  ) -> Int? {
    guard !options.isEmpty else { return nil }
    let delta = step >= 0 ? 1 : -1
    let start: Int
    if let currentIndex, currentIndex >= 0 && currentIndex < options.count {
      start = currentIndex
    } else {
      start = delta > 0 ? -1 : options.count
    }
    for offset in 1...options.count {
      let candidate = ((start + offset * delta) % options.count + options.count) % options.count
      if !options[candidate].isDisabled {
        return candidate
      }
    }
    return nil
  }
}

/// Filterable searchable dropdown selector supporting live text filtering, keyboard
/// `ArrowUp`/`ArrowDown`/`Enter`/`Escape`, and empty-match feedback.
public struct Combobox<Selection: Hashable & Sendable>: View {
  public let label: String
  public let placeholder: String
  public let options: [ComboboxOption<Selection>]
  public let selection: Binding<Selection?>
  public let emptyMessage: String
  public let keyPrefix: String?
  public let provenance: SourceProvenance
  @State private var query: String = ""
  @State private var isOpen: Bool = false
  @State private var highlightedIndex: Int = 0
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(
    _ label: String = "Select",
    selection: Binding<Selection?>,
    options: [ComboboxOption<Selection>],
    placeholder: String = "Search\u{2026}",
    emptyMessage: String = "No matching options",
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = label
    self.selection = selection
    self.options = options
    self.placeholder = placeholder
    self.emptyMessage = emptyMessage
    self.keyPrefix = keyPrefix
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public init(
    _ label: String = "Select",
    selection: Binding<Selection>,
    options: [ComboboxOption<Selection>],
    placeholder: String = "Search\u{2026}",
    emptyMessage: String = "No matching options",
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      label,
      selection: Binding<Selection?>(
        get: { selection.wrappedValue },
        set: { if let v = $0 { selection.wrappedValue = v } }
      ),
      options: options,
      placeholder: placeholder,
      emptyMessage: emptyMessage,
      keyPrefix: keyPrefix,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  public var body: some View {
    let prefix = keyPrefix ?? "combobox"
    let filtered = ComboboxFilter.filter(options, query: query)
    let clampedHighlight = filtered.isEmpty ? 0 : min(max(highlightedIndex, 0), filtered.count - 1)
    let selectedLabel = options.first { $0.id == selection.wrappedValue }?.label ?? ""
    let disabled = !isEnabled

    VStack(alignment: .leading, spacing: theme.spacing.xs) {
      triggerRow(
        selectedLabel: selectedLabel,
        prefix: prefix,
        disabled: disabled
      )
      if isOpen && !disabled {
        dropdownList(
          filtered: filtered,
          highlighted: clampedHighlight,
          prefix: prefix
        )
      }
    }
    .role(.group)
    .accessibilityLabel(label)
    .accessibilityValue(selectedLabel)
    .focusable(!disabled)
    .id(prefix)
    .onKeyDown { key in
      guard !disabled && key.isDown else { return false }
      return handleKey(key.code, filtered: filtered, highlighted: clampedHighlight)
    }
  }

  @AppActor
  private func triggerRow(selectedLabel: String, prefix: String, disabled: Bool) -> some View {
    HStack(alignment: .center, spacing: theme.spacing.xs) {
      TextField(placeholder, text: $query)
        .onTextChange { _ in
          isOpen = true
          highlightedIndex = 0
        }
        .disabled(disabled)
        .flexGrow(1)
        .id("\(prefix).input")

      Button(isOpen ? "\u{25B4}" : "\u{25BE}") {
        guard !disabled else { return }
        isOpen.toggle()
      }
      .disabled(disabled)
      .accessibilityLabel(selectedLabel.isEmpty ? "Toggle options" : selectedLabel)
      .id("\(prefix).toggle")
    }
  }

  @AppActor
  private func dropdownList(
    filtered: [ComboboxOption<Selection>],
    highlighted: Int,
    prefix: String
  ) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      if filtered.isEmpty {
        Text(emptyMessage)
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundSubtle)
          .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
          .id("\(prefix).empty")
      } else {
        ForEach(Array(filtered.enumerated()), id: \.element.id) { entry in
          optionRow(
            option: entry.element,
            index: entry.offset,
            isHighlighted: entry.offset == highlighted,
            isSelected: selection.wrappedValue == entry.element.id,
            prefix: prefix
          )
        }
      }
    }
    .padding(theme.spacing.xs)
    .background(theme.palette.surfaceElevated)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .role(.list)
    .id("\(prefix).list")
  }

  @AppActor
  private func optionRow(
    option: ComboboxOption<Selection>,
    index: Int,
    isHighlighted: Bool,
    isSelected: Bool,
    prefix: String
  ) -> some View {
    let bg: Color =
      if isHighlighted {
        theme.palette.accentSubtle
      } else if isSelected {
        theme.palette.surfaceInteractive
      } else {
        .clear
      }
    let fg: Color =
      option.isDisabled ? theme.palette.foregroundSubtle : theme.palette.foreground
    let binding = selection

    return HStack(alignment: .center, spacing: theme.spacing.xs) {
      Text(option.label)
        .font(theme.typography.callout)
        .fontWeight(isSelected ? .semiBold : .regular)
        .foregroundStyle(fg)
      Spacer()
      if let detail = option.detail, !detail.isEmpty {
        Text(detail)
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
      }
    }
    .padding(horizontal: theme.spacing.sm, vertical: 4)
    .background(bg)
    .cornerRadius(theme.radii.sm)
    .role(.listItem)
    .accessibilityLabel(option.label)
    .disabled(option.isDisabled)
    .id("\(prefix).opt.\(index)")
    .onPress {
      guard !option.isDisabled else { return }
      binding.wrappedValue = option.id
      query = option.label
      isOpen = false
    }
  }

  @AppActor
  private func handleKey(
    _ code: KeyCode,
    filtered: [ComboboxOption<Selection>],
    highlighted: Int
  ) -> Bool {
    switch code {
    case .arrowDown:
      if !isOpen {
        isOpen = true
        highlightedIndex = ComboboxFilter.nextSelectableIndex(in: filtered, from: nil, step: 1) ?? 0
      } else if let next = ComboboxFilter.nextSelectableIndex(
        in: filtered, from: highlighted, step: 1)
      {
        highlightedIndex = next
      }
      return true
    case .arrowUp:
      if !isOpen {
        isOpen = true
      }
      if let prev = ComboboxFilter.nextSelectableIndex(in: filtered, from: highlighted, step: -1) {
        highlightedIndex = prev
      }
      return true
    case .enter:
      guard isOpen, highlighted >= 0, highlighted < filtered.count else { return false }
      let chosen = filtered[highlighted]
      guard !chosen.isDisabled else { return false }
      selection.wrappedValue = chosen.id
      query = chosen.label
      isOpen = false
      return true
    case .escape:
      guard isOpen else { return false }
      isOpen = false
      return true
    default:
      return false
    }
  }
}

/// Pure numeric clamping, stepping, drag-scrubbing, and formatting math for `NumberField`.
public enum NumberFieldMath {
  /// Clamps `value` to finite bounds (mapping non-finite input to `bounds.lowerBound` or `0`).
  public static func clamp(_ value: Double, bounds: ClosedRange<Double>?) -> Double {
    guard value.isFinite else { return bounds?.lowerBound ?? 0.0 }
    guard let bounds else { return value }
    let lo = bounds.lowerBound.isFinite ? bounds.lowerBound : -Double.greatestFiniteMagnitude
    let hi = bounds.upperBound.isFinite ? bounds.upperBound : Double.greatestFiniteMagnitude
    let safeLo = min(lo, hi)
    let safeHi = max(lo, hi)
    return min(max(value, safeLo), safeHi)
  }

  /// Advances `value` by `delta` and clamps into `bounds`.
  public static func step(
    _ value: Double,
    delta: Double,
    bounds: ClosedRange<Double>?
  ) -> Double {
    let base = clamp(value, bounds: bounds)
    let safeDelta = delta.isFinite ? delta : 0.0
    return clamp(base + safeDelta, bounds: bounds)
  }

  /// Computes a scrubbed value from a horizontal drag `deltaX` in points.
  public static func scrub(
    startValue: Double,
    deltaX: Float,
    step: Double,
    pixelsPerStep: Double = 6.0,
    bounds: ClosedRange<Double>?
  ) -> Double {
    guard deltaX.isFinite, step.isFinite, step > 0, pixelsPerStep.isFinite, pixelsPerStep > 0
    else { return clamp(startValue, bounds: bounds) }
    let steps = (Double(deltaX) / pixelsPerStep).rounded(.towardZero)
    return clamp(startValue + steps * step, bounds: bounds)
  }

  /// Formats `value` with exact fixed decimal `precision` (`0...6`) without Foundation/ICU.
  public static func format(_ value: Double, precision: Int) -> String {
    guard value.isFinite else { return "0" }
    let p = min(max(precision, 0), 6)
    var scale = 1.0
    for _ in 0..<p { scale *= 10.0 }
    let rounded = (value * scale).rounded()
    if rounded == 0.0 {
      return p == 0 ? "0" : "0." + String(repeating: "0", count: p)
    }
    let isNeg = rounded < 0.0
    let mag = UInt64(min(abs(rounded), Double(UInt64.max / 2)))
    var intScale: UInt64 = 1
    for _ in 0..<p { intScale *= 10 }
    let intPart = mag / intScale
    let fracPart = mag % intScale
    let sign = isNeg ? "-" : ""
    if p == 0 { return "\(sign)\(intPart)" }
    let fracStr = String(fracPart)
    let padded =
      fracStr.count < p
      ? String(repeating: "0", count: p - fracStr.count) + fracStr
      : fracStr
    return "\(sign)\(intPart).\(padded)"
  }
}

@AppActor
private final class NumberFieldScrubState {
  var isDragging = false
  var dragStartX: Float = 0
  var dragStartValue: Double = 0
}

/// Interactive numeric input supporting range clamping, precision formatting, `+/-` buttons,
/// keyboard stepping, and horizontal pointer drag-scrubbing.
public struct NumberField: View {
  public let label: String
  public let value: Binding<Double>
  public let bounds: ClosedRange<Double>?
  public let step: Double
  public let precision: Int
  public let keyPrefix: String?
  public let provenance: SourceProvenance
  @State private var scrubState = NumberFieldScrubState()
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(
    _ label: String = "Value",
    value: Binding<Double>,
    in bounds: ClosedRange<Double>? = nil,
    step: Double = 1.0,
    precision: Int = 2,
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = label
    self.value = value
    self.bounds = bounds
    self.step = (step.isFinite && step > 0) ? step : 1.0
    self.precision = min(max(precision, 0), 6)
    self.keyPrefix = keyPrefix
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let prefix = keyPrefix ?? "numberfield"
    let current = NumberFieldMath.clamp(value.wrappedValue, bounds: bounds)
    let formatted = NumberFieldMath.format(current, precision: precision)
    let disabled = !isEnabled
    let binding = value
    let range = bounds
    let stepAmount = step
    let scrub = scrubState

    HStack(alignment: .center, spacing: theme.spacing.xs) {
      if !label.isEmpty {
        Text(label)
          .font(theme.typography.callout)
          .foregroundStyle(theme.palette.foregroundMuted)
          .onPointerEvent { event, _ in
            guard !disabled else { return }
            Self.handleScrub(
              event: event, scrub: scrub, binding: binding, step: stepAmount, bounds: range
            )
          }
      }
      Button("-") {
        guard !disabled else { return }
        binding.wrappedValue = NumberFieldMath.step(
          binding.wrappedValue, delta: -stepAmount, bounds: range
        )
      }
      .disabled(disabled)
      .accessibilityLabel("Decrement \(label)")
      .id("\(prefix).dec")

      Text(formatted)
        .font(theme.typography.mono)
        .foregroundStyle(disabled ? theme.palette.foregroundSubtle : theme.palette.foreground)
        .padding(horizontal: theme.spacing.sm, vertical: 4)
        .background(theme.palette.surfaceSubtle)
        .border(theme.palette.border, width: 1)
        .cornerRadius(theme.radii.sm)
        .id("\(prefix).value")
        .onPointerEvent { event, _ in
          guard !disabled else { return }
          Self.handleScrub(
            event: event, scrub: scrub, binding: binding, step: stepAmount, bounds: range
          )
        }

      Button("+") {
        guard !disabled else { return }
        binding.wrappedValue = NumberFieldMath.step(
          binding.wrappedValue, delta: stepAmount, bounds: range
        )
      }
      .disabled(disabled)
      .accessibilityLabel("Increment \(label)")
      .id("\(prefix).inc")
    }
    .role(.group)
    .accessibilityLabel(label)
    .accessibilityValue(formatted)
    .focusable(!disabled)
    .id(prefix)
    .onKeyDown { key in
      guard !disabled && key.isDown else { return false }
      let multiplier = key.modifiers.contains(.shift) ? 10.0 : 1.0
      switch key.code {
      case .arrowUp, .arrowRight:
        binding.wrappedValue = NumberFieldMath.step(
          binding.wrappedValue, delta: stepAmount * multiplier, bounds: range
        )
        return true
      case .arrowDown, .arrowLeft:
        binding.wrappedValue = NumberFieldMath.step(
          binding.wrappedValue, delta: -stepAmount * multiplier, bounds: range
        )
        return true
      default:
        return false
      }
    }
  }

  @AppActor
  private static func handleScrub(
    event: PointerEvent,
    scrub: NumberFieldScrubState,
    binding: Binding<Double>,
    step: Double,
    bounds: ClosedRange<Double>?
  ) {
    switch event.phase {
    case .down:
      guard (event.button ?? .primary) == .primary, event.position.x.isFinite else { return }
      scrub.isDragging = true
      scrub.dragStartX = event.position.x
      scrub.dragStartValue = NumberFieldMath.clamp(binding.wrappedValue, bounds: bounds)
    case .moved:
      guard scrub.isDragging, event.position.x.isFinite else { return }
      binding.wrappedValue = NumberFieldMath.scrub(
        startValue: scrub.dragStartValue,
        deltaX: event.position.x - scrub.dragStartX,
        step: step,
        bounds: bounds
      )
    case .up, .cancelled:
      scrub.isDragging = false
    case .entered, .exited:
      break
    }
  }
}
