package import SerenaLayout

/// Selectable graphemes in document order. A visual line can contain multiple directions
/// or more word starts than the native byte-sized indices can address.
package struct SemanticTextLayout: Sendable, Equatable {
  internal struct Run: Sendable, Equatable {
    let start: Int
    let continuesLine: Bool
    let rightToLeft: Bool
    var bounds: LayoutRect
    var lengths: [UInt8] = []
    var wordStarts: [UInt8] = []
    var positions: [Float] = []
    var widths: [Float] = []
    var value = ""
    var endsParagraph = false

    var end: Int { start + value.utf8.count }

    mutating func appendBounds(_ rect: LayoutRect) {
      let left = min(bounds.x, rect.x)
      let right = max(bounds.x + bounds.width, rect.x + rect.width)
      bounds.x = left
      bounds.width = right - left
      positions.append(rect.x)
      widths.append(rect.width)
    }

    mutating func finish(fallback: LayoutRect) {
      guard bounds.width.isFinite, positions.count == lengths.count else {
        bounds = fallback
        positions = []
        widths = []
        return
      }
      for i in positions.indices {
        let offset = positions[i] - bounds.x
        positions[i] = rightToLeft ? max(0, bounds.width - offset - widths[i]) : max(0, offset)
      }
    }
  }

  /// Matches the editor's word and punctuation runs, with trailing spaces owned by the word.
  private enum Category {
    case newline, space, word, punctuation

    init(_ ch: Character) {
      if ch.isNewline {
        self = .newline
      } else if ch.isWhitespace {
        self = .space
      } else if ch.isLetter || ch.isNumber || ch == "_" {
        self = .word
      } else {
        self = .punctuation
      }
    }

    func startsWord(after previous: Self) -> Bool {
      previous == .newline || (self != .space && self != .newline && self != previous)
    }
  }

  internal let source: String
  internal let head: Int?
  internal let upstream: Bool
  internal private(set) var runs: [Run]

  /// One committed leaf can contain many visual lines. A block separator belongs to the
  /// preceding leaf, so the ordered start offsets are sufficient to locate every run.
  package struct Leaf: Equatable, Sendable {
    package let id: SemanticNodeID
    let start: Int
    package let origin: SIMD2<Float>

    package init(id: SemanticNodeID, start: Int, origin: SIMD2<Float>) {
      self.id = id
      self.start = start
      self.origin = origin
    }
  }

  package var leaves: [Leaf] = []

  /// Map the immutable commit's run geometry into one presented frame. A translation
  /// only changes bounds. The character arrays are run-relative and can remain shared.
  package mutating func present(
    _ transform: (SemanticNodeID, LayoutRect) -> LayoutRect
  ) {
    guard !leaves.isEmpty else { return }
    var index = 0
    for i in runs.indices {
      while index + 1 < leaves.count && leaves[index + 1].start <= runs[i].start {
        index += 1
      }
      let initial = runs[i].bounds
      let resolved = transform(leaves[index].id, initial)
      guard resolved != initial, Self.valid(resolved) else { continue }
      runs[i].bounds = resolved
      guard initial.width > 0, resolved.width != initial.width else { continue }
      let scale = resolved.width / initial.width
      guard scale.isFinite else {
        runs[i].widths = []
        runs[i].positions = []
        continue
      }
      for j in runs[i].positions.indices {
        runs[i].positions[j] = min(resolved.width, runs[i].positions[j] * scale)
        runs[i].widths[j] = min(resolved.width, runs[i].widths[j] * scale)
      }
    }
  }

  /// Measure each source range once, in ascending UTF-8 order. The final empty range after
  /// a hard break (or in an empty editor) represents an insertion point on its own line.
  package init?(
    source: String, fallbackBounds: LayoutRect, head: Int? = nil, upstream: Bool = false,
    measure: (Range<Int>, Bool) -> (bounds: LayoutRect, rightToLeft: Bool)? = { _, _ in nil }
  ) {
    self.source = source
    self.head = head
    self.upstream = upstream
    let fallback = Self.valid(fallbackBounds) ? fallbackBounds : .zero
    var runs: [Run] = []
    var previous = Category.newline
    var offset = 0
    var run = Run(start: 0, continuesLine: false, rightToLeft: false, bounds: fallback)
    for character in source {
      // An individual grapheme longer than the ABI's byte limit has no lossless encoding.
      // Keep the field's accessible value and omit the invalid text provider.
      guard let length = UInt8(exactly: character.utf8.count) else { return nil }
      let end = offset + Int(length)
      let category = Category(character)
      let measured = measure(offset..<end, category == .newline)
      let rect = measured?.bounds
      let bounds = rect.flatMap { Self.valid($0) ? $0 : nil }
      let rtl = measured?.rightToLeft ?? false
      let startsLine = previous == .newline || bounds.map { $0.y != run.bounds.y } == true
      if startsLine || rtl != run.rightToLeft || run.lengths.count > Int(UInt8.max) {
        if !run.lengths.isEmpty {
          run.finish(fallback: fallback)
          runs.append(run)
        }
        run = Run(
          start: offset, continuesLine: !startsLine, rightToLeft: rtl, bounds: bounds ?? fallback)
      }
      if category.startsWord(after: previous) {
        run.wordStarts.append(UInt8(run.lengths.count))
      }
      if let bounds { run.appendBounds(bounds) }
      run.value.append(character)
      run.lengths.append(length)
      run.endsParagraph = category == .newline
      previous = category
      offset = end
    }
    if !run.lengths.isEmpty {
      run.finish(fallback: fallback)
      runs.append(run)
    }
    if previous == .newline {
      let caret = measure(offset..<offset, false)?.bounds
      let bounds = caret.flatMap { Self.valid($0) ? $0 : nil } ?? fallback
      runs.append(Run(start: offset, continuesLine: false, rightToLeft: false, bounds: bounds))
    }
    self.runs = runs
  }

  private static func valid(_ rect: LayoutRect) -> Bool {
    rect.x.isFinite && rect.y.isFinite && rect.width >= 0 && rect.height >= 0
      && (rect.x + rect.width).isFinite && (rect.y + rect.height).isFinite
  }
}

/// Run IDs live only in the native projection. Updating a field replaces its child list,
/// retiring runs when lines disappear, a field becomes secure, or its subtree is removed.
internal struct AccessKitTextDocument: Sendable, Equatable {
  let layout: SemanticTextLayout
  let ids: [SemanticNodeID]

  struct Position: Equatable {
    let id: SemanticNodeID
    let character: Int
  }

  static func project(
    _ nodes: [SemanticNodeID: SemanticNode]
  ) -> [SemanticNodeID: AccessKitTextDocument] {
    let editors = nodes.values.filter {
      ($0.role == .textField || $0.role == .multilineTextField)
        && $0.textSelection != nil && $0.value != nil
    }.sorted { $0.id < $1.id }
    var result: [SemanticNodeID: AccessKitTextDocument] = [:]
    var allocated: Set<SemanticNodeID> = []
    for editor in editors {
      guard let value = editor.value else { continue }
      let layout: SemanticTextLayout
      if let shape = editor.textLayout, shape.source.utf8.elementsEqual(value.utf8) {
        layout = shape
      } else if let plain = SemanticTextLayout(source: value, fallbackBounds: editor.bounds) {
        layout = plain
      } else {
        continue
      }
      // Start at a deterministic permutation of the owner. Reserve all reachable app IDs
      // first, including unchanged nodes omitted from this delta and synthetic inline links.
      var candidate = editor.id.rawValue &* 0x9E37_79B9_7F4A_7C15
      let ids = layout.runs.map { _ in
        repeat {
          candidate &+= 1
        } while nodes[SemanticNodeID(candidate)] != nil
          || !allocated.insert(SemanticNodeID(candidate)).inserted
        return SemanticNodeID(candidate)
      }
      result[editor.id] = Self(layout: layout, ids: ids)
    }
    return result
  }

  func selection(start: Int32, end: Int32) -> (anchor: Position, focus: Position)? {
    guard start >= 0, end >= start else { return nil }
    let lower = position(at: Int(start), upstream: start == end && layout.upstream)
    let upper = start == end ? lower : position(at: Int(end), upstream: true)
    return layout.head == Int(start) ? (upper, lower) : (lower, upper)
  }

  private func position(at offset: Int, upstream: Bool) -> Position {
    let runs = layout.runs
    var index = 0
    while index + 1 < runs.count {
      let run = runs[index]
      if offset < run.end || (offset == run.end && upstream && !run.endsParagraph) { break }
      index += 1
    }
    let run = runs[index]
    var byte = run.start
    var character = 0
    for length in run.lengths {
      byte += Int(length)
      if byte > offset { break }
      character += 1
    }
    return Position(id: ids[index], character: character)
  }
}
