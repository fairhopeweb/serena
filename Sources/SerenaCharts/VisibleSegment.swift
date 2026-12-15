internal import SerenaLayout

extension ChartLayout {
  /// Endpoints and bounds of a visible segment for which there is no on-screen sample.
  struct VisibleSegment {
    let start: Point
    let end: Point
    let bounds: LayoutRect
  }

  func visibleSegment(of shape: Shape, mark: ChartMark) -> VisibleSegment? {
    switch (shape, mark) {
    case (.line(let a?, let b), .line(let line)):
      return clip(a, b, radius: line.width / 2, baseline: nil)
    case (.area(let a?, let b, let baseline), .area):
      return clip(a, b, radius: 0, baseline: baseline)
    default:
      return nil
    }
  }

  /// Intersect the segment parameter with each visible axis interval. A filled
  /// area can reach the plot even where its entire upper edge falls outside.
  private func clip(
    _ start: Point, _ end: Point, radius: Float, baseline: Float?
  ) -> VisibleSegment? {
    let width = proxy.plotFrame.width
    let height = proxy.plotFrame.height
    var lower = 0.0
    var upper = 1.0
    func intersect(_ start: Float, _ end: Float, _ low: Float, _ high: Float) -> Bool {
      let delta = Double(end) - Double(start)
      if delta == 0 { return low <= start && start <= high }
      let a = (Double(low) - Double(start)) / delta
      let b = (Double(high) - Double(start)) / delta
      lower = max(lower, min(a, b))
      upper = min(upper, max(a, b))
      return lower <= upper
    }

    guard intersect(start.x, end.x, 0, width) else { return nil }
    if let baseline {
      let low: Float = baseline == 0 ? 0 : -.infinity
      let high: Float = baseline == height ? height : .infinity
      guard intersect(start.y, end.y, low, high) else { return nil }
    } else {
      guard intersect(start.y, end.y, 0, height) else { return nil }
    }

    func point(at t: Double) -> Point {
      let xy = SIMD2<Double>(start) * (1 - t) + SIMD2<Double>(end) * t
      return Point(min(width, max(0, Float(xy.x))), min(height, max(0, Float(xy.y))))
    }
    let a = point(at: lower)
    let b = point(at: upper)
    let left = max(0, min(a.x, b.x) - radius)
    let right = min(width, max(a.x, b.x) + radius)
    let top = max(0, min(a.y, b.y, baseline ?? a.y) - radius)
    let bottom = min(height, max(a.y, b.y, baseline ?? a.y) + radius)
    guard right > left, bottom > top else { return nil }
    return VisibleSegment(
      start: a, end: b,
      bounds: LayoutRect(x: left, y: top, width: right - left, height: bottom - top))
  }
}
