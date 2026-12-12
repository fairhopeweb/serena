private import SerenaA11y
internal import SerenaCore
private import SerenaHostSPI
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

/// Pure-Swift proleptic Gregorian calendar date with O(1) civil/epoch arithmetic and zero
/// `Foundation.Calendar` / ICU dependencies.
@frozen
public struct CalendarDate: BitwiseCopyable, Sendable, Equatable, Hashable, Comparable,
  CustomStringConvertible
{
  /// Day of week (`0 = Sunday` through `6 = Saturday`).
  @frozen
  public enum Weekday: Int, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
    case sunday = 0
    case monday = 1
    case tuesday = 2
    case wednesday = 3
    case thursday = 4
    case friday = 5
    case saturday = 6

    public var shortLabel: String {
      switch self {
      case .sunday: return "Su"
      case .monday: return "Mo"
      case .tuesday: return "Tu"
      case .wednesday: return "We"
      case .thursday: return "Th"
      case .friday: return "Fr"
      case .saturday: return "Sa"
      }
    }
  }

  private static let minSupportedYear = -1_000_000
  private static let maxSupportedYear = 1_000_000
  private static let minDaysSinceEpoch = -365_961_668
  private static let maxDaysSinceEpoch = 364_522_732

  public let year: Int
  public let month: Int
  public let day: Int

  /// Creates a validated calendar date, returning `nil` if `year`, `month`, or `day` is out of
  /// range.
  public init?(year: Int, month: Int, day: Int) {
    guard (Self.minSupportedYear...Self.maxSupportedYear).contains(year) else { return nil }
    guard (1...12).contains(month) else { return nil }
    let maxDay = Self.daysInMonth(year: year, month: month)
    guard (1...maxDay).contains(day) else { return nil }
    self.year = year
    self.month = month
    self.day = day
  }

  /// Creates a calendar date clamping `year`, `month`, and `day` into valid proleptic bounds.
  public init(clampingYear year: Int, month: Int, day: Int) {
    let clampedYear = min(max(year, Self.minSupportedYear), Self.maxSupportedYear)
    let clampedMonth = min(max(month, 1), 12)
    let maxDay = Self.daysInMonth(year: clampedYear, month: clampedMonth)
    self.year = clampedYear
    self.month = clampedMonth
    self.day = min(max(day, 1), maxDay)
  }

  /// Creates a calendar date from days since `1970-01-01` (Howard Hinnant's proleptic Gregorian
  /// civil-from-days algorithm), saturating safely on extreme `Int` values.
  public init(daysSinceEpoch z: Int) {
    let clampedZ = min(max(z, Self.minDaysSinceEpoch), Self.maxDaysSinceEpoch)
    let shifted = clampedZ + 719_468
    let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
    let doe = shifted - era * 146_097
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
    let y = yoe + era * 400
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let d = doy - (153 * mp + 2) / 5 + 1
    let m = mp < 10 ? mp + 3 : mp - 9
    self.year = y + (m <= 2 ? 1 : 0)
    self.month = m
    self.day = d
  }

  /// Returns `true` when `year` is a Gregorian leap year.
  public static func isLeapYear(_ year: Int) -> Bool {
    year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
  }

  /// Returns the number of calendar days in `(year, month)`.
  public static func daysInMonth(year: Int, month: Int) -> Int {
    switch month {
    case 1, 3, 5, 7, 8, 10, 12: return 31
    case 4, 6, 9, 11: return 30
    case 2: return isLeapYear(year) ? 29 : 28
    default: return 30
    }
  }

  /// Exact days since `1970-01-01` using Howard Hinnant's days-from-civil algorithm.
  public var daysSinceEpoch: Int {
    let y = year - (month <= 2 ? 1 : 0)
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let mAdj = month > 2 ? month - 3 : month + 9
    let doy = (153 * mAdj + 2) / 5 + day - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146_097 + doe - 719_468
  }

  /// Day of week for this calendar date (`1970-01-01` is `.thursday`).
  public var weekday: Weekday {
    let raw = ((daysSinceEpoch + 4) % 7 + 7) % 7
    return Weekday(rawValue: raw) ?? .sunday
  }

  /// First day of this date's month.
  public var firstOfMonth: CalendarDate {
    CalendarDate(clampingYear: year, month: month, day: 1)
  }

  /// ISO-8601 `YYYY-MM-DD` string representation.
  public var isoString: String {
    let yStr = Self.pad(year, width: 4)
    let mStr = Self.pad(month, width: 2)
    let dStr = Self.pad(day, width: 2)
    return "\(yStr)-\(mStr)-\(dStr)"
  }

  public var description: String { isoString }

  /// Returns a new date offset by `days` calendar days, saturating safely on `Int` overflow.
  public func addingDays(_ days: Int) -> CalendarDate {
    let (sum, overflow) = daysSinceEpoch.addingReportingOverflow(days)
    let target = overflow ? (days > 0 ? Self.maxDaysSinceEpoch : Self.minDaysSinceEpoch) : sum
    return CalendarDate(daysSinceEpoch: target)
  }

  /// Returns a new date shifted by `months` months, clamping `day` to the target month's length
  /// and saturating safely on `Int` overflow.
  public func addingMonths(_ months: Int) -> CalendarDate {
    let baseMonths = year * 12 + (month - 1)
    let minTotal = Self.minSupportedYear * 12
    let maxTotal = Self.maxSupportedYear * 12 + 11
    let (sum, overflow) = baseMonths.addingReportingOverflow(months)
    let totalMonths =
      overflow ? (months > 0 ? maxTotal : minTotal) : min(max(sum, minTotal), maxTotal)
    let targetYear: Int
    let zeroBasedMonth: Int
    if totalMonths >= 0 {
      targetYear = totalMonths / 12
      zeroBasedMonth = totalMonths % 12
    } else {
      targetYear = (totalMonths - 11) / 12
      zeroBasedMonth = totalMonths - targetYear * 12
    }
    return CalendarDate(clampingYear: targetYear, month: zeroBasedMonth + 1, day: day)
  }

  /// Clamps this date into optional closed `range`.
  public func clamped(to range: ClosedRange<CalendarDate>?) -> CalendarDate {
    guard let range else { return self }
    if self < range.lowerBound { return range.lowerBound }
    if self > range.upperBound { return range.upperBound }
    return self
  }

  /// Builds a 42-slot (6×7) month grid with leading/trailing `nil` padding cells.
  public static func monthGrid(
    year: Int,
    month: Int,
    firstWeekday: Weekday = .sunday
  ) -> [CalendarDate?] {
    let first = CalendarDate(clampingYear: year, month: month, day: 1)
    let leadingBlanks = (first.weekday.rawValue - firstWeekday.rawValue + 7) % 7
    let count = Self.daysInMonth(year: year, month: month)
    var cells: [CalendarDate?] = Array(repeating: nil, count: 42)
    for d in 1...count {
      let idx = leadingBlanks + (d - 1)
      if idx < cells.count {
        cells[idx] = CalendarDate(clampingYear: year, month: month, day: d)
      }
    }
    return cells
  }

  /// English month name for header display (`1...12`).
  public static func monthName(_ month: Int) -> String {
    switch month {
    case 1: return "January"
    case 2: return "February"
    case 3: return "March"
    case 4: return "April"
    case 5: return "May"
    case 6: return "June"
    case 7: return "July"
    case 8: return "August"
    case 9: return "September"
    case 10: return "October"
    case 11: return "November"
    case 12: return "December"
    default: return "Month"
    }
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    if lhs.year != rhs.year { return lhs.year < rhs.year }
    if lhs.month != rhs.month { return lhs.month < rhs.month }
    return lhs.day < rhs.day
  }

  private static func pad(_ value: Int, width: Int) -> String {
    let neg = value < 0
    let digits = String(value.magnitude)
    let padded =
      digits.count < width
      ? String(repeating: "0", count: width - digits.count) + digits
      : digits
    return neg ? "-" + padded : padded
  }
}

/// Interactive calendar month-grid date picker with prev/next month navigation, optional closed
/// range bounds clamping, and Left/Right/Up/Down keyboard navigation.
public struct DatePicker: View {
  internal let selection: Binding<CalendarDate>
  internal let range: ClosedRange<CalendarDate>?
  internal let label: String
  internal let firstWeekday: CalendarDate.Weekday
  internal let keyPrefix: String?
  internal let provenance: SourceProvenance
  @State private var displayedMonthAnchor: CalendarDate?
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  public init(
    _ label: String = "Date",
    selection: Binding<CalendarDate>,
    in range: ClosedRange<CalendarDate>? = nil,
    firstWeekday: CalendarDate.Weekday = .sunday,
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.label = label
    self.selection = selection
    self.range = range
    self.firstWeekday = firstWeekday
    self.keyPrefix = keyPrefix
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let prefix = keyPrefix ?? "datepicker"
    let current = selection.wrappedValue.clamped(to: range)
    let anchor = (displayedMonthAnchor ?? current.firstOfMonth).firstOfMonth
    let cells = CalendarDate.monthGrid(
      year: anchor.year, month: anchor.month, firstWeekday: firstWeekday
    )
    let weekdays = orderedWeekdays()
    let disabled = !isEnabled

    VStack(alignment: .leading, spacing: theme.spacing.sm) {
      headerBar(anchor: anchor, prefix: prefix, disabled: disabled)
      weekdayHeaderRow(weekdays: weekdays)
      monthGridRows(cells: cells, selected: current, prefix: prefix, disabled: disabled)
    }
    .padding(theme.spacing.sm)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .accessibilityRole(.group)
    .accessibilityLabel(label)
    .accessibilityValue(current.isoString)
    .focusable(!disabled)
    .id(prefix)
    .onKeyDown { key in
      guard !disabled && key.isDown else { return false }
      return handleArrowKey(key.code)
    }
  }

  private func orderedWeekdays() -> [CalendarDate.Weekday] {
    var list: [CalendarDate.Weekday] = []
    list.reserveCapacity(7)
    for offset in 0..<7 {
      let raw = (firstWeekday.rawValue + offset) % 7
      list.append(CalendarDate.Weekday(rawValue: raw) ?? .sunday)
    }
    return list
  }

  @AppActor
  private func headerBar(anchor: CalendarDate, prefix: String, disabled: Bool) -> some View {
    let title = "\(CalendarDate.monthName(anchor.month)) \(anchor.year)"
    return HStack(alignment: .center, spacing: theme.spacing.xs) {
      Button("<") {
        guard !disabled else { return }
        displayedMonthAnchor = anchor.addingMonths(-1).firstOfMonth
      }
      .disabled(disabled)
      .accessibilityLabel("Previous month")
      .id("\(prefix).prev")

      Spacer()
      Text(title)
        .font(theme.typography.callout)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.foreground)
        .id("\(prefix).title")
      Spacer()

      Button(">") {
        guard !disabled else { return }
        displayedMonthAnchor = anchor.addingMonths(1).firstOfMonth
      }
      .disabled(disabled)
      .accessibilityLabel("Next month")
      .id("\(prefix).next")
    }
  }

  @AppActor
  private func weekdayHeaderRow(weekdays: [CalendarDate.Weekday]) -> some View {
    HStack(alignment: .center, spacing: 2) {
      ForEach(weekdays, id: \.rawValue) { wd in
        Text(wd.shortLabel)
          .font(theme.typography.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
          .frame(width: 28, height: 20, alignment: .center)
      }
    }
  }

  @AppActor
  private func monthGridRows(
    cells: [CalendarDate?],
    selected: CalendarDate,
    prefix: String,
    disabled: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(0..<6, id: \.self) { row in
        HStack(alignment: .center, spacing: 2) {
          ForEach(0..<7, id: \.self) { col in
            dayCell(
              date: cells[row * 7 + col],
              selected: selected,
              prefix: prefix,
              disabled: disabled
            )
          }
        }
      }
    }
  }

  @AppActor
  private func dayCell(
    date: CalendarDate?,
    selected: CalendarDate,
    prefix: String,
    disabled: Bool
  ) -> AnyView {
    guard let date else {
      return AnyView(Box().frame(width: 28, height: 28))
    }
    let inBounds = range.map { $0.contains(date) } ?? true
    let cellDisabled = disabled || !inBounds
    let isSelected = date == selected
    let bg: Color = isSelected ? theme.palette.accent : .clear
    let fg: Color =
      if isSelected {
        theme.palette.foregroundOnAccent
      } else if cellDisabled {
        theme.palette.foregroundSubtle
      } else {
        theme.palette.foreground
      }
    let binding = selection
    let clampedRange = range

    let base = Text("\(date.day)")
      .font(theme.typography.caption)
      .fontWeight(isSelected ? .semiBold : .regular)
      .foregroundStyle(fg)
      .frame(width: 28, height: 28, alignment: .center)
      .background(bg)
      .cornerRadius(theme.radii.sm)
      .accessibilityRole(.button)
      .accessibilityLabel(date.isoString)
      .disabled(cellDisabled)
      .focusable(!cellDisabled)
      .id("\(prefix).day.\(date.isoString)")

    if cellDisabled {
      return AnyView(base)
    }
    return AnyView(
      base.onPress {
        let clamped = date.clamped(to: clampedRange)
        binding.wrappedValue = clamped
        displayedMonthAnchor = clamped.firstOfMonth
      }
    )
  }

  @AppActor
  private func handleArrowKey(_ code: KeyCode) -> Bool {
    let delta: Int
    switch code {
    case .arrowLeft: delta = -1
    case .arrowRight: delta = 1
    case .arrowUp: delta = -7
    case .arrowDown: delta = 7
    default: return false
    }
    let next = selection.wrappedValue.addingDays(delta).clamped(to: range)
    selection.wrappedValue = next
    displayedMonthAnchor = next.firstOfMonth
    return true
  }
}
