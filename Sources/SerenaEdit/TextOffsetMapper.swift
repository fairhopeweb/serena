/// A scalar boundary mapper for UTF-16 document engines. Interior byte offsets and offsets
/// between surrogate halves round down. Endpoints outside the document clamp to its bounds.
/// Holds the original string and walks its scalar view without building a lookup table.
public struct TextOffsetMapper: Sendable {
  private let text: String

  public init(_ text: String) { self.text = text }

  public func utf8Offset(forUTF16 offset: Int) -> Int {
    var units = 0
    var bytes = 0
    for scalar in text.unicodeScalars {
      units += scalar.utf16.count
      if units > offset { break }
      bytes += scalar.utf8.count
    }
    return bytes
  }

  public func utf16Offset(forUTF8 offset: Int) -> Int {
    var units = 0
    var bytes = 0
    for scalar in text.unicodeScalars {
      bytes += scalar.utf8.count
      if bytes > offset { break }
      units += scalar.utf16.count
    }
    return units
  }

  public func utf8Range(forUTF16 range: Range<Int>) -> Range<Int> {
    utf8Offset(forUTF16: range.lowerBound)..<utf8Offset(forUTF16: range.upperBound)
  }

  public func utf16Range(forUTF8 range: Range<Int>) -> Range<Int> {
    utf16Offset(forUTF8: range.lowerBound)..<utf16Offset(forUTF8: range.upperBound)
  }
}

/// Decision returned by an insertion hook before the committed document changes.
public enum TextEditAction: Sendable, Equatable {
  case insert
  case replace(String)
  /// The delegate handled the edit or rejected it. Discard any provisional text.
  case handled
}

/// A platform composition update with its state immediately before delivery.
public struct IMECompositionEvent: Sendable, Equatable {
  public let event: IMEEvent
  public let state: IMEState
  public let replacementRange: Range<Int>

  public init(event: IMEEvent, state: IMEState, replacementRange: Range<Int>) {
    self.event = event
    self.state = state
    self.replacementRange = replacementRange
  }
}
