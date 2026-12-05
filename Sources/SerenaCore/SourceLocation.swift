/// Zero-boilerplate source provenance attached to views, retained nodes, and agent tree dumps.
///
/// Captured automatically via default `#fileID`, `#line`, and `#column` arguments so coding agents
/// can trace any rendered pixel or semantic node back to the exact Swift declaration that created it.
@frozen
public struct SourceProvenance: Sendable, Equatable, Hashable, CustomStringConvertible {
  public let fileID: String
  public let line: UInt32
  public let column: UInt32

  @inlinable
  public init(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.fileID = "\(fileID)"
    self.line = UInt32(truncatingIfNeeded: line)
    self.column = UInt32(truncatingIfNeeded: column)
  }

  public var description: String {
    "\(fileID):\(line):\(column)"
  }
}
