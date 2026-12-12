internal import SerenaRuntime

enum CodeInput {
  case lines([String])
  case source(String)
}

/// Retained at the view's structural path. Row builders capture a document snapshot, not
/// mutable state, so their line indices and tokens always belong to the same revision.
@AppActor
final class CodeHighlighting {
  private var source: String?
  private(set) var document = IncrementalSyntaxDocument(lines: [], language: .plain)

  func resolve(_ input: CodeInput, language: CodeLanguage) -> IncrementalSyntaxDocument {
    switch input {
    case .lines(let lines):
      source = nil
      document.synchronize(with: lines, language: language)
    case .source(let text):
      if let source, sameSourceBytes(source, text) {
        document.setLanguage(language)
      } else {
        document.synchronize(with: CodeView.splitSourceLines(text), language: language)
      }
      source = text
    }
    return document
  }
}

/// Each side advances only over the lines it contains. A hunk header separates unrelated
/// stretches of source; an open comment or string cannot propagate across omitted lines.
struct DiffHighlighting {
  private struct Hunk {
    var old = IncrementalSyntaxDocument(lines: [], language: .plain)
    var new = IncrementalSyntaxDocument(lines: [], language: .plain)
  }

  private struct Position {
    let hunk: Int
    let old: Int?
    let new: Int?
  }

  private var hunks: [Hunk] = []
  private var positions: [Position] = []
  private(set) var splitRows: [SplitDiffRow] = []

  func oldTokens(at index: Int) -> [SyntaxToken] {
    let position = positions[index]
    guard let line = position.old else { return [] }
    return hunks[position.hunk].old.tokens(forLine: line)
  }

  func newTokens(at index: Int) -> [SyntaxToken] {
    let position = positions[index]
    guard let line = position.new else { return [] }
    return hunks[position.hunk].new.tokens(forLine: line)
  }

  mutating func update(lines: [DiffLine], mode: DiffMode, language: CodeLanguage) {
    splitRows = mode == .split ? SplitDiffView.buildSplitRows(from: lines) : []
    let count = mode == .split ? splitRows.count : lines.count
    positions.removeAll(keepingCapacity: true)
    positions.reserveCapacity(count)
    var hunk = 0
    var old: [String] = []
    var new: [String] = []
    for index in 0..<count {
      let left: DiffLine?
      let right: DiffLine?
      if mode == .split {
        left = splitRows[index].left
        right = splitRows[index].right
      } else {
        let line = lines[index]
        left = line.kind == .context || line.kind == .removed ? line : nil
        right = line.kind == .context || line.kind == .added ? line : nil
      }
      positions.append(
        Position(
          hunk: hunk, old: left == nil ? nil : old.count, new: right == nil ? nil : new.count)
      )
      if left == nil && right == nil {
        synchronize(hunk, old: old, new: new, language: language)
        hunk += 1
        old = []
        new = []
      } else {
        if let left { old.append(left.text) }
        if let right { new.append(right.text) }
      }
    }
    synchronize(hunk, old: old, new: new, language: language)
    hunks.removeSubrange((hunk + 1)...)
  }

  private mutating func synchronize(
    _ index: Int, old: [String], new: [String], language: CodeLanguage
  ) {
    if index == hunks.count { hunks.append(Hunk()) }
    hunks[index].old.synchronize(with: old, language: language)
    hunks[index].new.synchronize(with: new, language: language)
  }
}

@AppActor
final class DiffHighlightingCache {
  private var lines: [DiffLine] = []
  private var mode: DiffMode = .split
  private var language: CodeLanguage = .plain
  private(set) var snapshot = DiffHighlighting()

  func resolve(lines: [DiffLine], mode: DiffMode, language: CodeLanguage) -> DiffHighlighting {
    let cached = self.lines
    if self.mode != mode || self.language != language || !cached.span.isIdentical(to: lines.span) {
      snapshot.update(lines: lines, mode: mode, language: language)
      self.lines = lines
      self.mode = mode
      self.language = language
    }
    return snapshot
  }
}
