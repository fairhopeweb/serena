/// Safety limits protecting `TextEdit` against multi-megabyte paste bombs and unbounded history.
public struct InputBudget: Sendable, Equatable, Hashable {
  public static let defaultMaxBytes = 1_048_576
  public static let defaultMaxSingleInsertBytes = 65_536

  /// Maximum total UTF-8 byte length permitted in the document.
  public var maxBytes: Int
  /// Maximum UTF-8 bytes accepted from a single insert/paste operation.
  public var maxSingleInsertBytes: Int
  /// Maximum number of undo history entries retained.
  public var maxUndoEntries: Int

  public static var `default`: Self { Self() }

  public init(
    maxBytes: Int = Self.defaultMaxBytes,
    maxSingleInsertBytes: Int = Self.defaultMaxSingleInsertBytes,
    maxUndoEntries: Int = EditHistory.defaultMaxEntries
  ) {
    self.maxBytes = max(maxBytes, 0)
    self.maxSingleInsertBytes = max(maxSingleInsertBytes, 0)
    self.maxUndoEntries = max(maxUndoEntries, 0)
  }

  /// Truncates `text` to at most `maxBytes` UTF-8 bytes without splitting any Unicode scalar.
  public static func clampUTF8Prefix(_ text: String, maxBytes: Int) -> String {
    guard maxBytes > 0 else { return "" }
    let total = text.utf8.count
    guard total > maxBytes else { return text }
    let snapped = UTF8Boundary.snapToScalar(in: text, offset: maxBytes, roundUp: false)
    guard snapped > 0 else { return "" }
    let endIdx = text.utf8.index(text.utf8.startIndex, offsetBy: snapped)
    return String(text[..<endIdx])
  }
}

/// Outcome of a budget-enforced text insertion into `TextEdit`.
public struct BudgetedInsertResult: Sendable, Equatable, Hashable {
  public let insertedBytes: Int
  public let truncatedBytes: Int
  public let wasTruncated: Bool

  public init(insertedBytes: Int, truncatedBytes: Int) {
    self.insertedBytes = max(insertedBytes, 0)
    self.truncatedBytes = max(truncatedBytes, 0)
    self.wasTruncated = truncatedBytes > 0
  }
}

extension TextEdit {
  /// Applies an insert/paste command clamped strictly to `budget` on valid UTF-8 scalar boundaries.
  @discardableResult
  public mutating func applyBudgetedInsert(
    _ inserted: String,
    budget: InputBudget,
    at timestamp: Duration? = nil
  ) -> BudgetedInsertResult {
    if history.maxEntries > budget.maxUndoEntries {
      history.maxEntries = budget.maxUndoEntries
    }

    let replacedBytes = coalescedReplacedByteCount()
    let baseDocBytes = max(text.utf8.count - replacedBytes, 0)
    let remainingDocBytes = max(budget.maxBytes - baseDocBytes, 0)
    let caretCount = max(selectionSet.count, 1)
    let perCaretAllowed = min(budget.maxSingleInsertBytes, remainingDocBytes / caretCount)

    let requestedBytes = inserted.utf8.count
    let clamped = InputBudget.clampUTF8Prefix(inserted, maxBytes: perCaretAllowed)
    let actualBytes = clamped.utf8.count
    let truncated = max(requestedBytes - actualBytes, 0)

    if clamped.isEmpty && replacedBytes == 0 {
      return BudgetedInsertResult(insertedBytes: 0, truncatedBytes: truncated)
    }

    apply(.insertText(clamped), timestamp: timestamp)
    return BudgetedInsertResult(insertedBytes: actualBytes, truncatedBytes: truncated)
  }

  private func coalescedReplacedByteCount() -> Int {
    let ranges = selectionSet.selections
      .map { coverPills($0.range) }
      .filter { !$0.isEmpty }
      .sorted { $0.lowerBound < $1.lowerBound }
    guard !ranges.isEmpty else { return 0 }
    var total = 0
    var curLo = ranges[0].lowerBound
    var curHi = ranges[0].upperBound
    for range in ranges.dropFirst() {
      if range.lowerBound <= curHi {
        curHi = max(curHi, range.upperBound)
      } else {
        total += curHi - curLo
        curLo = range.lowerBound
        curHi = range.upperBound
      }
    }
    total += curHi - curLo
    return total
  }
}
