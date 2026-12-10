private import Synchronization

/// Process-wide interning cache for compile-time `StaticString` file IDs so thousands of retained
/// nodes originating from the same Swift file share one `String` buffer with zero per-node heap
/// allocation.
@safe
@usableFromInline
internal enum FileIDInterner {
  private struct Key: Hashable, Sendable {
    let start: UInt
    let count: Int
  }

  private static let maxEntries = 4_096
  private static let cache = Mutex<[Key: String]>([:])

  @usableFromInline
  internal static func intern(_ fileID: StaticString) -> String {
    guard fileID.hasPointerRepresentation else {
      return "\(fileID)"
    }
    let key = Key(
      start: UInt(bitPattern: unsafe fileID.utf8Start),
      count: fileID.utf8CodeUnitCount
    )
    return cache.withLock { table in
      if let existing = table[key] {
        return existing
      }
      let created = "\(fileID)"
      if table.count < maxEntries {
        table[key] = created
      }
      return created
    }
  }
}

/// Zero-boilerplate source provenance attached to views, retained nodes, and agent tree dumps.
///
/// Captured automatically via default `#fileID`, `#line`, and `#column` arguments so coding agents
/// can trace any rendered pixel or semantic node back to the exact Swift declaration.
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
    self.fileID = FileIDInterner.intern(fileID)
    self.line = UInt32(truncatingIfNeeded: line)
    self.column = UInt32(truncatingIfNeeded: column)
  }

  public var description: String {
    "\(fileID):\(line):\(column)"
  }
}
