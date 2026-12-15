public import SerenaLayout

/// A snapshot of one chart's measured plot. Positions are in points relative to
/// `plotFrame.origin`. Subtract that origin from chart-local pointer coordinates.
public struct ChartProxy: Sendable {
  public let plotFrame: LayoutRect
  let x: ChartScale
  let y: ChartScale

  init(x: ChartAxis, y: ChartAxis, size: SIMD2<Float>) {
    self.x = x.scale
    self.y = y.scale
    let width = size.x.isFinite ? max(0, size.x) : 0
    let height = size.y.isFinite ? max(0, size.y) : 0
    let left = min(width, y.extent ?? 54)
    let bottom = min(height, x.extent ?? 22)
    plotFrame = LayoutRect(x: left, y: 0, width: width - left, height: height - bottom)
  }

  public func value<Value: ChartValue>(atX position: Float, as: Value.Type) -> Value? {
    guard plotFrame.width > 0,
      let coordinate = x.coordinate(at: Double(position) / Double(plotFrame.width))
    else { return nil }
    return Value(chartCoordinate: coordinate)
  }

  public func value<Value: ChartValue>(atY position: Float, as: Value.Type) -> Value? {
    guard plotFrame.height > 0, position >= 0, position <= plotFrame.height else { return nil }
    let fraction = Double(position) / Double(plotFrame.height)
    guard let coordinate = y.coordinate(at: y.bandCount == nil ? 1 - fraction : fraction)
    else { return nil }
    return Value(chartCoordinate: coordinate)
  }

  public func position(forX value: some ChartValue) -> Float? {
    positionX(value.chartCoordinate)
  }

  public func position(forY value: some ChartValue) -> Float? {
    positionY(value.chartCoordinate)
  }

  func positionX(_ value: ChartCoordinate) -> Float? {
    guard let t = x.fraction(value), (0...1).contains(t), plotFrame.width > 0 else { return nil }
    return Float(t * Double(plotFrame.width))
  }

  func positionY(_ value: ChartCoordinate) -> Float? {
    guard let t = y.fraction(value), (0...1).contains(t), plotFrame.height > 0 else { return nil }
    return Float((y.bandCount == nil ? 1 - t : t) * Double(plotFrame.height))
  }
}
