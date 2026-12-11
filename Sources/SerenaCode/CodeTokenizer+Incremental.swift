/// Cached per-line incremental syntax highlighting document supporting O(affected-lines) edits.
///
/// Re-lexing stops immediately as soon as a re-tokenized line's `endState` converges with the
/// previously cached `endState` for that line.
public struct IncrementalSyntaxDocument: Sendable, Equatable {
  internal struct CachedLine: Sendable, Equatable {
    var startState: LineLexState
    var endState: LineLexState
    var tokens: [SyntaxToken]
    var hitBudget: Bool
  }

  public private(set) var language: CodeLanguage
  public private(set) var lines: [String]
  public private(set) var stepBudget: StepBudget
  /// Number of lines re-tokenized during the most recent construction or edit operation.
  package private(set) var lastRelexedLineCount: Int
  internal var cache: [CachedLine]

  public init(
    lines: [String],
    language: CodeLanguage,
    stepBudget: StepBudget = .default
  ) {
    self.language = language
    self.lines = lines
    self.stepBudget = stepBudget
    self.cache = []
    self.lastRelexedLineCount = 0
    self.relexAll()
  }

  public init(
    source: String,
    language: CodeLanguage,
    stepBudget: StepBudget = .default
  ) {
    self.init(
      lines: CodeView.splitSourceLines(source),
      language: language,
      stepBudget: stepBudget
    )
  }

  /// Total number of lines in the document.
  public var lineCount: Int { lines.count }

  /// Cached lossless syntax tokens for line `index` (empty when out of bounds).
  public func tokens(forLine index: Int) -> [SyntaxToken] {
    guard index >= 0 && index < cache.count else { return [] }
    return cache[index].tokens
  }

  /// Cached lexer state exiting line `index` (`.initial` when out of bounds).
  package func state(afterLine index: Int) -> LineLexState {
    guard index >= 0 && index < cache.count else { return .initial }
    return cache[index].endState
  }

  /// Whether line `index` hit the configured `stepBudget` during its last tokenization.
  public func hitBudget(forLine index: Int) -> Bool {
    guard index >= 0 && index < cache.count else { return false }
    return cache[index].hitBudget
  }

  /// Replaces a single line at `index` and incrementally re-lexes forward until `endState`
  /// converges with the cached state. Returns the range of re-lexed line indices.
  @discardableResult
  public mutating func replaceLine(at index: Int, with newLine: String) -> Range<Int> {
    guard index >= 0 && index < lines.count else {
      lastRelexedLineCount = 0
      return 0..<0
    }
    return replaceLines(in: index..<(index + 1), with: [newLine])
  }

  /// Replaces `range` of lines with `newLines` and propagates lexical state forward only while
  /// line exit states diverge from the previous cache. Returns the range of re-lexed lines.
  @discardableResult
  public mutating func replaceLines(
    in range: Range<Int>,
    with newLines: [String]
  ) -> Range<Int> {
    let clampedLower = min(max(range.lowerBound, 0), lines.count)
    let clampedUpper = min(max(range.upperBound, clampedLower), lines.count)
    let safeRange = clampedLower..<clampedUpper

    lines.replaceSubrange(safeRange, with: newLines)
    let placeholder = CachedLine(
      startState: .initial,
      endState: .initial,
      tokens: [],
      hitBudget: false
    )
    cache.replaceSubrange(
      safeRange,
      with: repeatElement(placeholder, count: newLines.count)
    )

    guard !lines.isEmpty else {
      lastRelexedLineCount = 0
      return 0..<0
    }

    let startLine = min(clampedLower, lines.count)
    let forcedEnd = clampedLower + newLines.count
    var state = startLine > 0 ? cache[startLine - 1].endState : .initial
    var cursor = startLine
    var relexed = 0

    while cursor < lines.count {
      let existing = cache[cursor]
      if cursor >= forcedEnd && existing.startState == state {
        break
      }
      let result = CodeTokenizer.tokenizeLine(
        lines[cursor],
        language: language,
        initialState: state,
        stepBudget: stepBudget
      )
      cache[cursor] = CachedLine(
        startState: state,
        endState: result.endState,
        tokens: result.tokens,
        hitBudget: result.hitBudget
      )
      relexed += 1
      let nextState = result.endState
      let converged = cursor >= forcedEnd && existing.endState == nextState
      state = nextState
      cursor += 1
      if converged {
        break
      }
    }

    lastRelexedLineCount = relexed
    return startLine..<(startLine + relexed)
  }

  /// Changes the document language and re-lexes all lines from scratch.
  public mutating func setLanguage(_ newLanguage: CodeLanguage) {
    guard newLanguage != language else {
      lastRelexedLineCount = 0
      return
    }
    language = newLanguage
    relexAll()
  }

  private mutating func relexAll() {
    var rebuilt: [CachedLine] = []
    rebuilt.reserveCapacity(lines.count)
    var state = LineLexState.initial
    for line in lines {
      let result = CodeTokenizer.tokenizeLine(
        line,
        language: language,
        initialState: state,
        stepBudget: stepBudget
      )
      rebuilt.append(
        CachedLine(
          startState: state,
          endState: result.endState,
          tokens: result.tokens,
          hitBudget: result.hitBudget
        )
      )
      state = result.endState
    }
    cache = rebuilt
    lastRelexedLineCount = lines.count
  }
}
