public import SerenaCore
public import SerenaText

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

// MARK: - Portable SerenaTextAttributes

/// Foreground color attribute key for `FoundationEssentials.AttributedString`.
public enum ForegroundColorAttribute: AttributedStringKey {
  public typealias Value = Color
  public static let name = "Serena.foregroundColor"
}

/// Font weight attribute key for `FoundationEssentials.AttributedString`.
public enum FontWeightAttribute: AttributedStringKey {
  public typealias Value = FontWeight
  public static let name = "Serena.fontWeight"
}

/// Italic slant attribute key for `FoundationEssentials.AttributedString`.
public enum ItalicAttribute: AttributedStringKey {
  public typealias Value = Bool
  public static let name = "Serena.italic"
}

/// Underline decoration attribute key for `FoundationEssentials.AttributedString`.
public enum UnderlineAttribute: AttributedStringKey {
  public typealias Value = Bool
  public static let name = "Serena.underline"
}

/// Strikethrough decoration attribute key for `FoundationEssentials.AttributedString`.
public enum StrikethroughAttribute: AttributedStringKey {
  public typealias Value = Bool
  public static let name = "Serena.strikethrough"
}

/// Hyperlink destination attribute key for `FoundationEssentials.AttributedString`.
public enum LinkAttribute: AttributedStringKey {
  public typealias Value = URL
  public static let name = "Serena.link"
}

/// Cross-platform `AttributeScope` exposing Serena's rich text attributes on both Darwin and
/// Linux `FoundationEssentials` with zero Apple-only attribute scope dependencies.
public struct SerenaTextAttributes: AttributeScope {
  public let foregroundColor: ForegroundColorAttribute
  public let fontWeight: FontWeightAttribute
  public let italic: ItalicAttribute
  public let underline: UnderlineAttribute
  public let strikethrough: StrikethroughAttribute
  public let link: LinkAttribute
}

extension AttributeDynamicLookup {
  /// Enables concise dot-syntax lookup (`attr[range].foregroundColor = ...`) for
  /// `SerenaTextAttributes` keys across Darwin and Linux.
  public subscript<T: AttributedStringKey>(
    dynamicMember keyPath: KeyPath<SerenaTextAttributes, T>
  ) -> T {
    self[T.self]
  }
}

// MARK: - AttributedString <-> TextSpan Codec

/// Pure-Swift converter translating `FoundationEssentials.AttributedString` runs with
/// `SerenaTextAttributes` into UTF-8 byte-range `SerenaText.TextSpan` records and synchronizing
/// plain-text edits while preserving surrounding rich attribute runs.
package enum SerenaAttributedTextCodec {
  /// Extracts plain UTF-8 text and exact UTF-8 byte-range `TextSpan`s from `attributed`.
  package static func extractPlainTextAndSpans(
    from attributed: AttributedString
  ) -> (text: String, spans: [TextSpan]) {
    let extracted = extractPlainTextSpansAndLinks(from: attributed)
    return (extracted.text, extracted.spans)
  }

  /// Extracts plain UTF-8 text, UTF-8 byte-range `TextSpan`s, and sanitized inline `TextLinkRange`s
  /// from `attributed`.
  internal static func extractPlainTextSpansAndLinks(
    from attributed: AttributedString, allowedSchemes: Set<String> = []
  ) -> (text: String, spans: [TextSpan], links: [TextLinkRange]) {
    var plain = ""
    var spans: [TextSpan] = []
    var links: [TextLinkRange] = []
    var byteOffset = 0

    for run in attributed.runs {
      let slice = String(attributed.characters[run.range])
      let byteLen = slice.utf8.count
      guard byteLen > 0 else { continue }
      plain.append(slice)
      let byteRange = byteOffset..<(byteOffset + byteLen)
      byteOffset += byteLen

      let color = run[ForegroundColorAttribute.self]
      let weight = run[FontWeightAttribute.self]
      let italic = run[ItalicAttribute.self]
      let underline = run[UnderlineAttribute.self]
      let strikethrough = run[StrikethroughAttribute.self]
      let rawLinkURL =
        run[LinkAttribute.self] ?? run[AttributeScopes.FoundationAttributes.LinkAttribute.self]
      let safeLink = rawLinkURL.flatMap {
        SerenaURLSanitizer.sanitize($0.absoluteString, allowedSchemes: allowedSchemes)
      }
      if let safeLink {
        links.append(TextLinkRange(range: byteRange, url: safeLink))
      }
      let effectiveUnderline = underline ?? (safeLink != nil ? true : nil)

      let hasOverrides =
        safeLink != nil || color != nil || weight != nil || italic != nil
        || effectiveUnderline != nil
        || strikethrough != nil
      if hasOverrides {
        spans.append(
          TextSpan(
            range: byteRange,
            color: color,
            weight: weight,
            style: italic.map { $0 ? .italic : .normal },
            underline: effectiveUnderline,
            strikethrough: strikethrough
          )
        )
      }
    }
    return (plain, spans, links)
  }

  /// Applies a plain-text edit from `oldAttributed` to `newText` by replacing only the minimal
  /// changed character subrange so unaffected `SerenaTextAttributes` runs remain intact.
  package static func applyPlainTextEdit(
    oldAttributed: AttributedString,
    newText: String
  ) -> AttributedString {
    let oldChars = oldAttributed.characters
    let oldPlain = String(oldChars)
    if oldPlain.utf8.elementsEqual(newText.utf8) {
      return oldAttributed
    }
    if oldChars.isEmpty {
      return AttributedString(newText)
    }

    var oldStart = oldChars.startIndex
    var newStart = newText.startIndex
    while oldStart < oldChars.endIndex && newStart < newText.endIndex
      && oldChars[oldStart].utf8.elementsEqual(newText[newStart].utf8)
    {
      oldStart = oldChars.index(after: oldStart)
      newStart = newText.index(after: newStart)
    }

    var oldEnd = oldChars.endIndex
    var newEnd = newText.endIndex
    while oldEnd > oldStart && newEnd > newStart {
      let prevOld = oldChars.index(before: oldEnd)
      let prevNew = newText.index(before: newEnd)
      if !oldChars[prevOld].utf8.elementsEqual(newText[prevNew].utf8) {
        break
      }
      oldEnd = prevOld
      newEnd = prevNew
    }

    let insertedSlice = String(newText[newStart..<newEnd])
    var replacement = AttributedString(insertedSlice)
    if !insertedSlice.isEmpty,
      let inheritedAttrs = inheritedAttributes(in: oldAttributed, around: oldStart)
    {
      replacement.mergeAttributes(inheritedAttrs, mergePolicy: .keepNew)
    }

    var updated = oldAttributed
    updated.replaceSubrange(oldStart..<oldEnd, with: replacement)
    return updated
  }

  private static func inheritedAttributes(
    in attributed: AttributedString,
    around insertionIndex: AttributedString.Index
  ) -> AttributeContainer? {
    if insertionIndex > attributed.startIndex {
      let prev = attributed.index(beforeCharacter: insertionIndex)
      let next = attributed.index(afterCharacter: prev)
      if let run = attributed[prev..<next].runs.first {
        return run.attributes
      }
    }
    if insertionIndex < attributed.endIndex {
      let next = attributed.index(afterCharacter: insertionIndex)
      if let run = attributed[insertionIndex..<next].runs.first {
        return run.attributes
      }
    }
    return nil
  }
}

extension Text {
  /// Creates a rich `Text` view from a portable `FoundationEssentials.AttributedString` styled
  /// with `SerenaTextAttributes` (including glyph-accurate inline `LinkAttribute` ranges).
  public init(
    _ attributedContent: AttributedString,
    style: TextStyle? = nil,
    allowedSchemes: Set<String> = [],
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    let extracted = SerenaAttributedTextCodec.extractPlainTextSpansAndLinks(
      from: attributedContent, allowedSchemes: allowedSchemes
    )
    self.init(
      extracted.text, spans: extracted.spans, style: style,
      fileID: fileID, line: line, column: column
    )
    self.linkRanges = extracted.links
  }
}
