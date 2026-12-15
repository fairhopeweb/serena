public import SerenaCore
public import SerenaUI

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

/// Equal-duration buckets aligned to the Unix epoch. A day spans exactly 86,400 seconds.
public enum ChartTimeUnit: Int, Sendable {
  case minute = 60
  case hour = 3600
  case day = 86400

  func bucket(_ date: Date) -> (ChartCoordinate, ChartCoordinate) {
    let seconds = Double(rawValue)
    let start = (date.timeIntervalSince1970 / seconds).rounded(.down) * seconds
    return (
      .date(Date(timeIntervalSince1970: start)),
      .date(Date(timeIntervalSince1970: start + seconds))
    )
  }
}

/// Positive and negative values stack independently, in declaration order.
public struct BarMark: Sendable {
  enum Dimension: Sendable {
    case vertical(ChartCoordinate, ChartCoordinate?, Double)
    case horizontal(String, Double)
    case interval(ChartCoordinate, ChartCoordinate, String)
  }

  let dimension: Dimension
  let size: Float?
  let series: String
  let color: Color
  let cornerRadius: Float

  /// A vertical bar centered on a category, number or date.
  public init(
    x: some ChartValue, y: Double, width: Float? = nil, series: String = "",
    color: Color = .blue, cornerRadius: Float = 0
  ) {
    self.dimension = .vertical(x.chartCoordinate, nil, y)
    self.size = width
    self.series = series
    self.color = color
    self.cornerRadius = cornerRadius
  }

  /// A time-bucketed bar occupying the interval that contains the date.
  public init(
    x: Date, y: Double, unit: ChartTimeUnit, series: String = "",
    color: Color = .blue, cornerRadius: Float = 0
  ) {
    let (start, end) = unit.bucket(x)
    self.dimension = .vertical(start, end, y)
    self.size = nil
    self.series = series
    self.color = color
    self.cornerRadius = cornerRadius
  }

  /// A horizontal bar in a named lane.
  public init(
    x: Double, y: String, height: Float? = nil, series: String = "",
    color: Color = .blue, cornerRadius: Float = 0
  ) {
    self.dimension = .horizontal(y, x)
    self.size = height
    self.series = series
    self.color = color
    self.cornerRadius = cornerRadius
  }

  /// A Gantt interval with independent start and end positions.
  public init<Value: ChartValue>(
    xStart: Value, xEnd: Value, y: String, height: Float? = nil, series: String = "",
    color: Color = .blue, cornerRadius: Float = 0
  ) {
    self.dimension = .interval(xStart.chartCoordinate, xEnd.chartCoordinate, y)
    self.size = height
    self.series = series
    self.color = color
    self.cornerRadius = cornerRadius
  }
}

/// Samples of a series are joined in declaration order, even when series are interleaved.
public struct LineMark: Sendable {
  let x: ChartCoordinate
  let y: ChartCoordinate
  let series: String
  let color: Color
  let width: Float

  public init(
    x: some ChartValue, y: some ChartValue, series: String = "",
    color: Color = .blue, width: Float = 2
  ) {
    self.x = x.chartCoordinate
    self.y = y.chartCoordinate
    self.series = series
    self.color = color
    self.width = width
  }
}

/// An independent series filled to a numeric baseline.
public struct AreaMark: Sendable {
  let x: ChartCoordinate
  let y: Double
  let baseline: Double
  let series: String
  let color: Color

  public init(
    x: some ChartValue, y: Double, baseline: Double = 0, series: String = "",
    color: Color = .blue.opacity(0.25)
  ) {
    self.x = x.chartCoordinate
    self.y = y
    self.baseline = baseline
    self.series = series
    self.color = color
  }
}

/// A scatter point or single sample with an explicit radius in points.
public struct PointMark: Sendable {
  let x: ChartCoordinate
  let y: ChartCoordinate
  let series: String
  let color: Color
  let radius: Float

  public init(
    x: some ChartValue, y: some ChartValue, series: String = "",
    color: Color = .blue, radius: Float = 3
  ) {
    self.x = x.chartCoordinate
    self.y = y.chartCoordinate
    self.series = series
    self.color = color
    self.radius = radius
  }
}

/// A highlighted interval, optionally bounded along the vertical axis.
public struct RectangleMark: Sendable {
  let start: ChartCoordinate
  let end: ChartCoordinate
  let y: (ChartCoordinate, ChartCoordinate)?
  let color: Color

  public init<Value: ChartValue>(
    xStart: Value, xEnd: Value, color: Color = .blue.opacity(0.15)
  ) {
    start = xStart.chartCoordinate
    end = xEnd.chartCoordinate
    y = nil
    self.color = color
  }

  public init<X: ChartValue, Y: ChartValue>(
    xStart: X, xEnd: X, yStart: Y, yEnd: Y, color: Color = .blue.opacity(0.15)
  ) {
    start = xStart.chartCoordinate
    end = xEnd.chartCoordinate
    y = (yStart.chartCoordinate, yEnd.chartCoordinate)
    self.color = color
  }
}

/// An annotated solid or dashed vertical or horizontal reference line.
public struct RuleMark: Sendable {
  let coordinate: ChartCoordinate
  let vertical: Bool
  let color: Color
  let style: StrokeStyle
  let annotation: String?

  public init(
    x: some ChartValue, color: Color = .blue, style: StrokeStyle = StrokeStyle(),
    annotation: String? = nil
  ) {
    coordinate = x.chartCoordinate
    vertical = true
    self.color = color
    self.style = style
    self.annotation = annotation
  }

  public init(
    y: some ChartValue, color: Color = .blue, style: StrokeStyle = StrokeStyle(),
    annotation: String? = nil
  ) {
    coordinate = y.chartCoordinate
    vertical = false
    self.color = color
    self.style = style
    self.annotation = annotation
  }
}
