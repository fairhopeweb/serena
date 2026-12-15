internal import SerenaUI

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

/// The same formatter supplies visible tick labels and per-mark accessibility values.
/// Set `extent` to zero to hide labels while keeping the axis scale and optional grid.
public struct ChartAxis: Sendable {
  let scale: ChartScale
  let tickCount: Int
  let extent: Float?
  let grid: Bool
  let label: @AppActor @Sendable (ChartCoordinate) -> String

  private init<Value: ChartValue>(
    _ scale: ChartScale, tickCount: Int, extent: Float?, grid: Bool,
    label: @escaping @AppActor @Sendable (Value) -> String
  ) {
    self.scale = scale
    self.tickCount = min(max(tickCount, 2), 256)
    self.extent = extent.map { $0.isFinite ? max($0, 0) : 0 }
    self.grid = grid
    self.label = { coordinate in
      guard let value = Value(chartCoordinate: coordinate) else { return "" }
      return label(value)
    }
  }

  /// A continuous numeric axis, with evenly spaced ticks including both endpoints.
  public static func linear(
    _ domain: ClosedRange<Double>, tickCount: Int = 5, extent: Float? = nil, grid: Bool = true,
    label: @escaping @AppActor @Sendable (Double) -> String
  ) -> Self {
    Self(.linear(domain), tickCount: tickCount, extent: extent, grid: grid, label: label)
  }

  /// A continuous elapsed-time axis.
  public static func time(
    _ domain: ClosedRange<Date>, tickCount: Int = 5, extent: Float? = nil, grid: Bool = true,
    label: @escaping @AppActor @Sendable (Date) -> String
  ) -> Self {
    Self(.time(domain), tickCount: tickCount, extent: extent, grid: grid, label: label)
  }

  /// Reserves a band for each distinct key in declaration order, including empty bands.
  public static func categories(
    _ domain: [String], extent: Float? = nil, grid: Bool = false,
    label: @escaping @AppActor @Sendable (String) -> String
  ) -> Self {
    Self(.categories(domain), tickCount: domain.count, extent: extent, grid: grid, label: label)
  }

  func ticks() -> [ChartCoordinate] {
    if case .bands(let keys, _) = scale {
      return keys.map { .category($0) }
    }
    if let first = scale.coordinate(at: 0), first == scale.coordinate(at: 1) {
      return [first]
    }
    return (0..<tickCount).compactMap { index in
      scale.coordinate(at: Double(index) / Double(tickCount - 1))
    }
  }
}
