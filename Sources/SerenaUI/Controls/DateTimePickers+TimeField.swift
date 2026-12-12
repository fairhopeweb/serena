private import SerenaA11y
internal import SerenaCore
private import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

/// Pure-Swift wall-clock time (`hour: 0...23`, `minute: 0...59`, `second: 0...59`).
@frozen
public struct ClockTime: BitwiseCopyable, Sendable, Equatable, Hashable, Comparable,
  CustomStringConvertible
{
  public var hour: Int
  public var minute: Int
  public var second: Int

  public init(hour: Int = 0, minute: Int = 0, second: Int = 0) {
    self.hour = Self.wrap(hour, mod: 24)
    self.minute = Self.wrap(minute, mod: 60)
    self.second = Self.wrap(second, mod: 60)
  }

  public var isPM: Bool { hour >= 12 }

  public var hour12: Int {
    let rem = hour % 12
    return rem == 0 ? 12 : rem
  }

  public var totalSeconds: Int { hour * 3_600 + minute * 60 + second }

  public func addingHours(_ delta: Int) -> ClockTime {
    ClockTime(hour: hour + delta, minute: minute, second: second)
  }

  public func addingMinutes(_ delta: Int) -> ClockTime {
    let total = Self.wrap(totalSeconds + delta * 60, mod: 86_400)
    return ClockTime(hour: total / 3_600, minute: (total % 3_600) / 60, second: total % 60)
  }

  public func addingSeconds(_ delta: Int) -> ClockTime {
    let total = Self.wrap(totalSeconds + delta, mod: 86_400)
    return ClockTime(hour: total / 3_600, minute: (total % 3_600) / 60, second: total % 60)
  }

  public func togglingAMPM() -> ClockTime {
    ClockTime(hour: (hour + 12) % 24, minute: minute, second: second)
  }

  /// Formats this time in 24-hour (`"14:05"`) or 12-hour (`"02:05 PM"`) notation.
  public func formatted(use24Hour: Bool = true, showSeconds: Bool = false) -> String {
    let h = Self.twoDigit(use24Hour ? hour : hour12)
    let m = Self.twoDigit(minute)
    let core = showSeconds ? "\(h):\(m):\(Self.twoDigit(second))" : "\(h):\(m)"
    return use24Hour ? core : "\(core) \(isPM ? "PM" : "AM")"
  }

  public var description: String { formatted(use24Hour: true, showSeconds: true) }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.totalSeconds < rhs.totalSeconds
  }

  private static func wrap(_ value: Int, mod: Int) -> Int {
    let rem = value % mod
    return rem < 0 ? rem + mod : rem
  }

  private static func twoDigit(_ value: Int) -> String {
    value < 10 ? "0\(value)" : "\(value)"
  }
}

/// Interactive wall-clock time editor supporting 12h/24h display, optional seconds, stepper
/// controls, AM/PM toggle, and ArrowUp/ArrowDown keyboard adjustment.
public struct TimeField: View {
  @frozen
  public enum Segment: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
    case hour = 0
    case minute = 1
    case second = 2
  }

  internal let label: String
  internal let time: Binding<ClockTime>
  internal let use24Hour: Bool
  internal let showSeconds: Bool
  internal let keyPrefix: String?
  internal let provenance: SourceProvenance
  @State private var activeSegment: Segment = .hour
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(
    _ label: String = "Time",
    time: Binding<ClockTime>,
    use24Hour: Bool = true,
    showSeconds: Bool = false,
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = label
    self.time = time
    self.use24Hour = use24Hour
    self.showSeconds = showSeconds
    self.keyPrefix = keyPrefix
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let prefix = keyPrefix ?? "timefield"
    let current = time.wrappedValue
    let disabled = !isEnabled
    let hourDisplay = use24Hour ? current.hour : current.hour12

    HStack(alignment: .center, spacing: theme.spacing.xs) {
      segmentControl(
        value: hourDisplay, segment: .hour, prefix: "\(prefix).hour", disabled: disabled
      )
      Text(":").font(theme.typography.mono).foregroundStyle(theme.palette.foregroundMuted)
      segmentControl(
        value: current.minute, segment: .minute, prefix: "\(prefix).minute", disabled: disabled
      )
      if showSeconds {
        Text(":").font(theme.typography.mono).foregroundStyle(theme.palette.foregroundMuted)
        segmentControl(
          value: current.second, segment: .second, prefix: "\(prefix).second", disabled: disabled
        )
      }
      if !use24Hour {
        Button(current.isPM ? "PM" : "AM") {
          guard !disabled else { return }
          time.wrappedValue = time.wrappedValue.togglingAMPM()
        }
        .disabled(disabled)
        .accessibilityLabel("Toggle AM or PM")
        .id("\(prefix).ampm")
      }
    }
    .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .accessibilityRole(.group)
    .accessibilityLabel(label)
    .accessibilityValue(current.formatted(use24Hour: use24Hour, showSeconds: showSeconds))
    .focusable(!disabled)
    .id(prefix)
    .onKeyDown { key in
      guard !disabled && key.isDown else { return false }
      return handleKey(key.code)
    }
  }

  @AppActor
  private func segmentControl(
    value: Int,
    segment: Segment,
    prefix: String,
    disabled: Bool
  ) -> some View {
    let isActive = activeSegment == segment
    let text = value < 10 ? "0\(value)" : "\(value)"
    return HStack(alignment: .center, spacing: 2) {
      Button("-") {
        guard !disabled else { return }
        activeSegment = segment
        adjust(segment: segment, delta: -1)
      }
      .disabled(disabled)
      .id("\(prefix).dec")

      Text(text)
        .font(theme.typography.mono)
        .foregroundStyle(isActive ? theme.palette.accent : theme.palette.foreground)
        .padding(horizontal: 6, vertical: 2)
        .background(isActive ? theme.palette.accentSubtle : theme.palette.surfaceSubtle)
        .cornerRadius(theme.radii.sm)
        .onPress { activeSegment = segment }
        .id("\(prefix).val")

      Button("+") {
        guard !disabled else { return }
        activeSegment = segment
        adjust(segment: segment, delta: 1)
      }
      .disabled(disabled)
      .id("\(prefix).inc")
    }
  }

  @AppActor
  private func adjust(segment: Segment, delta: Int) {
    switch segment {
    case .hour: time.wrappedValue = time.wrappedValue.addingHours(delta)
    case .minute: time.wrappedValue = time.wrappedValue.addingMinutes(delta)
    case .second: time.wrappedValue = time.wrappedValue.addingSeconds(delta)
    }
  }

  @AppActor
  private func handleKey(_ code: KeyCode) -> Bool {
    switch code {
    case .arrowUp:
      adjust(segment: activeSegment, delta: 1)
      return true
    case .arrowDown:
      adjust(segment: activeSegment, delta: -1)
      return true
    case .arrowLeft:
      activeSegment = activeSegment == .second ? .minute : .hour
      return true
    case .arrowRight:
      if activeSegment == .hour {
        activeSegment = .minute
      } else if showSeconds {
        activeSegment = .second
      }
      return true
    default:
      return false
    }
  }
}
