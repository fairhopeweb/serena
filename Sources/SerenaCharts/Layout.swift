internal import SerenaLayout
internal import SerenaUI

/// Plot-local geometry shared by drawing and the semantic tree.
struct ChartLayout {
  typealias Point = SIMD2<Float>

  enum Shape {
    case box(LayoutRect)
    case dot(Point)
    case line(Point?, Point)
    case area(Point?, Point, Float)
    case rule(Point, Point)
  }

  struct Element {
    let index: Int
    let shape: Shape
    let bounds: LayoutRect?
    let segment: VisibleSegment?
  }

  private struct Stack: Hashable {
    let key: ChartCoordinate
    let end: ChartCoordinate?
    let negative: Bool
    let horizontal: Bool
  }

  let proxy: ChartProxy
  private(set) var elements: [Element] = []
  private var totals: [Stack: Double] = [:]
  private var lines: [String: Point] = [:]
  private var areas: [String: Point] = [:]

  private var width: Float { proxy.plotFrame.width }
  private var height: Float { proxy.plotFrame.height }

  init(proxy: ChartProxy, marks: [ChartMark]) {
    self.proxy = proxy
    guard width > 0, height > 0 else { return }
    elements.reserveCapacity(marks.count)
    for (index, mark) in marks.enumerated() {
      if let shape = place(mark) {
        let rect = bounds(of: shape, mark: mark)
        let segment = rect == nil ? visibleSegment(of: shape, mark: mark) : nil
        elements.append(
          Element(index: index, shape: shape, bounds: rect ?? segment?.bounds, segment: segment))
      }
    }
  }

  private mutating func place(_ mark: ChartMark) -> Shape? {
    switch mark {
    case .bar(let bar):
      return placeBar(bar)
    case .rectangle(let rect):
      guard let x = interval(rect.start, rect.end, horizontal: true) else { return nil }
      if let (start, end) = rect.y {
        guard let y = interval(start, end, horizontal: false) else { return nil }
        return box(x, y)
      }
      return box(x, 0...height)
    case .point(let point):
      guard let x = proxy.positionX(point.x), let y = proxy.positionY(point.y),
        point.radius.isFinite, point.radius > 0
      else { return nil }
      return .dot(Point(x, y))
    case .line(let line):
      guard let end = sample(line.x, line.y), line.width.isFinite, line.width > 0 else {
        lines[line.series] = nil
        return nil
      }
      let start = lines.updateValue(end, forKey: line.series)
      return .line(start, end)
    case .area(let area):
      guard let end = sample(area.x, .number(area.y)),
        let base = proxy.y.fraction(.number(area.baseline))
      else {
        areas[area.series] = nil
        return nil
      }
      let start = areas.updateValue(end, forKey: area.series)
      return .area(start, end, Float((1 - min(1, max(0, base))) * Double(height)))
    case .rule(let rule):
      guard rule.style.lineWidth.isFinite, rule.style.lineWidth > 0 else { return nil }
      if rule.vertical {
        guard let x = proxy.positionX(rule.coordinate) else { return nil }
        return .rule(Point(x, 0), Point(x, height))
      }
      guard let y = proxy.positionY(rule.coordinate) else { return nil }
      return .rule(Point(0, y), Point(width, y))
    }
  }

  /// Series segments may cross the viewport even if neither endpoint is visible.
  /// The plot canvas clips them. Invalid samples explicitly break the series.
  private func sample(_ x: ChartCoordinate, _ y: ChartCoordinate) -> Point? {
    guard let u = proxy.x.fraction(x), let v = proxy.y.fraction(y) else { return nil }
    let point = Point(
      Float(u * Double(width)), Float((proxy.y.bandCount == nil ? 1 - v : v) * Double(height)))
    guard point.x.isFinite, point.y.isFinite else { return nil }
    return point
  }

  private mutating func placeBar(_ bar: BarMark) -> Shape? {
    if let size = bar.size, !size.isFinite || size <= 0 { return nil }
    switch bar.dimension {
    case .vertical(let key, let end, let value):
      let band: ClosedRange<Float>?
      if let end {
        band = interval(key, end, horizontal: true)
      } else {
        band = centered(on: key, size: bar.size, horizontal: true)
      }
      guard let band,
        let extent = stack(key, end, value: value, horizontal: false)
      else { return nil }
      return box(band, extent)
    case .horizontal(let lane, let value):
      let key = ChartCoordinate.category(lane)
      guard let band = centered(on: key, size: bar.size, horizontal: false),
        let extent = stack(key, nil, value: value, horizontal: true)
      else { return nil }
      return box(extent, band)
    case .interval(let start, let end, let lane):
      guard let band = centered(on: .category(lane), size: bar.size, horizontal: false),
        let extent = interval(start, end, horizontal: true)
      else { return nil }
      return box(extent, band)
    }
  }

  private mutating func stack(
    _ key: ChartCoordinate, _ end: ChartCoordinate?, value: Double, horizontal: Bool
  ) -> ClosedRange<Float>? {
    guard value.isFinite else { return nil }
    let stack = Stack(key: key, end: end, negative: value < 0, horizontal: horizontal)
    let base = totals[stack] ?? 0
    let top = base + value
    guard top.isFinite else { return nil }
    totals[stack] = top
    return interval(.number(base), .number(top), horizontal: horizontal)
  }

  private func centered(
    on key: ChartCoordinate, size: Float?, horizontal: Bool
  ) -> ClosedRange<Float>? {
    guard let center = horizontal ? proxy.positionX(key) : proxy.positionY(key) else {
      return nil
    }
    let length = horizontal ? width : height
    let count = (horizontal ? proxy.x : proxy.y).bandCount
    let half = (size ?? count.map { length / Float($0) * 0.8 } ?? 8) / 2
    return max(0, center - half)...min(length, center + half)
  }

  private func interval(
    _ first: ChartCoordinate, _ last: ChartCoordinate, horizontal: Bool
  ) -> ClosedRange<Float>? {
    let scale = horizontal ? proxy.x : proxy.y
    guard let a = scale.fraction(first), let b = scale.fraction(last) else { return nil }
    let padding = scale.bandCount.map { 0.5 / Double($0) } ?? 0
    let lower = max(0, min(a, b) - padding)
    let upper = min(1, max(a, b) + padding)
    guard lower < upper || (lower == upper && a == b) else { return nil }
    let extent = Double(horizontal ? width : height)
    if horizontal || scale.bandCount != nil {
      return Float(lower * extent)...Float(upper * extent)
    }
    return Float((1 - upper) * extent)...Float((1 - lower) * extent)
  }

  private func box(_ x: ClosedRange<Float>, _ y: ClosedRange<Float>) -> Shape {
    .box(
      LayoutRect(
        x: x.lowerBound, y: y.lowerBound,
        width: x.upperBound - x.lowerBound, height: y.upperBound - y.lowerBound))
  }

  private func bounds(of shape: Shape, mark: ChartMark) -> LayoutRect? {
    switch shape {
    case .box(let rect):
      return rect
    case .dot(let p), .line(_, let p), .area(_, let p, _):
      guard (0...width).contains(p.x), (0...height).contains(p.y) else { return nil }
      let radius: Float
      if case .point(let point) = mark { radius = point.radius } else { radius = 3 }
      let left = max(0, p.x - radius)
      let top = max(0, p.y - radius)
      return LayoutRect(
        x: left, y: top, width: min(width, p.x + radius) - left,
        height: min(height, p.y + radius) - top)
    case .rule(let a, let b):
      return LayoutRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }
  }
}
