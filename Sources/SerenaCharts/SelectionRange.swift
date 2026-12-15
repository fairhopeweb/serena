/// A selected interval in the order displayed by a chart's X axis.
public protocol ChartSelectionRange<Value>: Equatable, Sendable {
  associatedtype Value: ChartValue

  var lowerBound: Value { get }
  var upperBound: Value { get }
  func contains(_ value: Value) -> Bool
  init?(from start: Value, to end: Value, in proxy: ChartProxy)
}

extension ClosedRange: ChartSelectionRange where Bound: ChartValue {
  public init?(from start: Bound, to end: Bound, in proxy: ChartProxy) {
    guard proxy.x.bandCount == nil, start <= end || end < start else { return nil }
    self = Swift.min(start, end)...Swift.max(start, end)
  }
}

/// The contiguous slice of the categorical domain covered by a drag, in display order.
public struct ChartCategoryRange: ChartSelectionRange {
  public let values: ArraySlice<String>
  private let indexes: [String: Int]

  public init?(from start: String, to end: String, in proxy: ChartProxy) {
    guard case .bands(let domain, let indexes) = proxy.x,
      let a = indexes[start], let b = indexes[end]
    else { return nil }
    self.indexes = indexes
    values = domain[min(a, b)...max(a, b)]
  }

  public var lowerBound: String { values[values.startIndex] }
  public var upperBound: String { values[values.index(before: values.endIndex)] }

  public func contains(_ value: String) -> Bool {
    guard let index = indexes[value] else { return false }
    return values.indices.contains(index)
  }
}
