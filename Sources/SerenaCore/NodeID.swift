/// Stable unique identifier for a retained runtime node across commits, layout, motion,
/// scroll physics, and hit testing.
@frozen
public struct NodeID:
  RawRepresentable, ExpressibleByIntegerLiteral, BitwiseCopyable, Sendable, Equatable, Hashable,
  Codable, CustomStringConvertible
{
  public let rawValue: UInt64

  @inlinable
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @inlinable
  public init(_ rawValue: UInt64) {
    self.rawValue = rawValue
  }

  @inlinable
  public init(integerLiteral value: UInt64) {
    self.rawValue = value
  }

  public var description: String {
    "NodeID(\(rawValue))"
  }
}
