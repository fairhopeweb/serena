#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

/// A typed chart domain. Dates and numbers remain distinct even at the Unix epoch.
public enum ChartCoordinate: Hashable, Sendable {
  case number(Double)
  case date(Date)
  case category(String)
}

/// A value that can be plotted and recovered from a chart interaction.
public protocol ChartValue: Comparable, Sendable {
  associatedtype SelectionRange: ChartSelectionRange<Self> = ClosedRange<Self>

  var chartCoordinate: ChartCoordinate { get }
  init?(chartCoordinate: ChartCoordinate)
}

extension Double: ChartValue {
  public var chartCoordinate: ChartCoordinate { .number(self) }

  public init?(chartCoordinate: ChartCoordinate) {
    guard case .number(let value) = chartCoordinate, value.isFinite else { return nil }
    self = value
  }
}

extension Float: ChartValue {
  public var chartCoordinate: ChartCoordinate { .number(Double(self)) }

  public init?(chartCoordinate: ChartCoordinate) {
    guard case .number(let value) = chartCoordinate, Float(value).isFinite else { return nil }
    self = Float(value)
  }
}

extension Int: ChartValue {
  public var chartCoordinate: ChartCoordinate { .number(Double(self)) }

  /// A scrubber over integral measurements snaps to the nearest integer.
  public init?(chartCoordinate: ChartCoordinate) {
    guard case .number(let value) = chartCoordinate else { return nil }
    self.init(exactly: value.rounded())
  }
}

extension Date: ChartValue {
  public var chartCoordinate: ChartCoordinate { .date(self) }

  public init?(chartCoordinate: ChartCoordinate) {
    guard case .date(let date) = chartCoordinate, date.timeIntervalSinceReferenceDate.isFinite
    else { return nil }
    self = date
  }
}

extension String: ChartValue {
  public typealias SelectionRange = ChartCategoryRange
  public var chartCoordinate: ChartCoordinate { .category(self) }

  public init?(chartCoordinate: ChartCoordinate) {
    guard case .category(let key) = chartCoordinate else { return nil }
    self = key
  }
}

/// Coordinates keep Double precision until the normalized fraction enters layout space.
enum ChartScale: Sendable {
  case linear(ClosedRange<Double>)
  case time(ClosedRange<Date>)
  case bands([String], [String: Int])

  static func categories(_ domain: [String]) -> Self {
    var keys: [String] = []
    var indexes: [String: Int] = [:]
    for key in domain where indexes[key] == nil {
      indexes[key] = keys.count
      keys.append(key)
    }
    return .bands(keys, indexes)
  }

  var bandCount: Int? {
    guard case .bands(let keys, _) = self else { return nil }
    return keys.count
  }

  func fraction(_ value: ChartCoordinate) -> Double? {
    switch (self, value) {
    case (.linear(let domain), .number(let number)):
      return normalize(number, domain.lowerBound, domain.upperBound)
    case (.time(let domain), .date(let date)):
      return normalize(
        date.timeIntervalSinceReferenceDate, domain.lowerBound.timeIntervalSinceReferenceDate,
        domain.upperBound.timeIntervalSinceReferenceDate)
    case (.bands(let keys, let indexes), .category(let key)):
      guard let index = indexes[key] else { return nil }
      return (Double(index) + 0.5) / Double(keys.count)
    default:
      return nil
    }
  }

  func coordinate(at fraction: Double) -> ChartCoordinate? {
    guard (0...1).contains(fraction) else { return nil }
    switch self {
    case .linear(let domain):
      guard let value = interpolate(fraction, domain.lowerBound, domain.upperBound)
      else { return nil }
      return .number(value)
    case .time(let domain):
      guard
        let value = interpolate(
          fraction, domain.lowerBound.timeIntervalSinceReferenceDate,
          domain.upperBound.timeIntervalSinceReferenceDate)
      else { return nil }
      return .date(Date(timeIntervalSinceReferenceDate: value))
    case .bands(let keys, _):
      guard !keys.isEmpty else { return nil }
      return .category(keys[min(Int(fraction * Double(keys.count)), keys.count - 1)])
    }
  }

  private func normalize(_ value: Double, _ low: Double, _ high: Double) -> Double? {
    guard low.isFinite, high.isFinite, value.isFinite else { return nil }
    if low == high { return value == low ? 0.5 : nil }
    let span = high - low
    let fraction =
      span.isFinite
      ? (value - low) / span
      : (value / 2 - low / 2) / (high / 2 - low / 2)
    return fraction.isFinite ? fraction : nil
  }

  private func interpolate(_ t: Double, _ low: Double, _ high: Double) -> Double? {
    guard low.isFinite, high.isFinite else { return nil }
    if low == high || t == 0 { return low }
    if t == 1 { return high }
    let span = high - low
    let value = span.isFinite ? low + t * span : (1 - t) * low + t * high
    return value.isFinite ? min(high, max(low, value)) : nil
  }
}
