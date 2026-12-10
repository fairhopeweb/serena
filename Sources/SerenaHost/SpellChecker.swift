private import SerenaCore
private import Synchronization

#if os(macOS) && canImport(CSerenaMacDesktop)
  internal import CSerenaMacDesktop
#endif

/// Misspelled word span expressed as UTF-8 byte offsets into the checked text.
public struct MisspelledRange: Sendable, Equatable, Hashable {
  public let byteRange: Range<Int>
  public let word: String

  public init(byteRange: Range<Int>, word: String) {
    let lo = max(byteRange.lowerBound, 0)
    let hi = max(byteRange.upperBound, lo)
    self.byteRange = lo..<hi
    self.word = word
  }
}

/// Platform-agnostic spellchecking backend protocol.
public protocol SpellCheckDriver: Sendable {
  func check(_ text: String, language: String) -> [MisspelledRange]
  func suggestions(for word: String, language: String) -> [String]
  func learnWord(_ word: String)
  func ignoreWord(_ word: String)
}

/// macOS `NSSpellChecker` driver isolated inside a `@safe` leaf backed by `CSerenaMacDesktop`.
@safe
public final class MacSpellCheckDriver: SpellCheckDriver, Sendable {
  private struct LocalLexicon: Sendable {
    var learned: Set<String> = []
    var ignored: Set<String> = []
  }

  private let lexicon = Mutex(LocalLexicon())

  public init() {}

  public func check(_ text: String, language: String = "en") -> [MisspelledRange] {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      let utf8 = Array(text.utf8)
      guard !utf8.isEmpty else { return [] }
      let maxRanges = 512
      var rawRanges = [SerenaMacSpellRange](
        repeating: SerenaMacSpellRange(byte_offset: 0, byte_length: 0),
        count: maxRanges
      )
      let found: Int = utf8.withUnsafeBytes { raw in
        guard let base = unsafe raw.baseAddress?.assumingMemoryBound(to: CChar.self) else {
          return 0
        }
        return language.withCString { cLang in
          rawRanges.withUnsafeMutableBufferPointer { outBuf in
            Int(
              unsafe serena_mac_spell_check_utf8(
                base,
                utf8.count,
                cLang,
                outBuf.baseAddress,
                outBuf.count
              )
            )
          }
        }
      }
      guard found > 0 else { return [] }
      let (learned, ignored) = lexicon.withLock { ($0.learned, $0.ignored) }
      var results: [MisspelledRange] = []
      results.reserveCapacity(min(found, maxRanges))
      for i in 0..<min(found, maxRanges) {
        let start = Int(rawRanges[i].byte_offset)
        let len = Int(rawRanges[i].byte_length)
        guard start >= 0 && len > 0 && start <= utf8.count - len else { continue }
        let word = String(decoding: utf8[start..<(start + len)], as: UTF8.self)
        let lower = word.lowercased()
        if learned.contains(lower) || ignored.contains(lower) { continue }
        results.append(MisspelledRange(byteRange: start..<(start + len), word: word))
      }
      return results
    #else
      _ = (text, language)
      return []
    #endif
  }

  public func suggestions(for word: String, language: String = "en") -> [String] {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      let utf8 = Array(word.utf8)
      guard !utf8.isEmpty else { return [] }
      var outBuf = [CChar](repeating: 0, count: 4_096)
      let written: Int = utf8.withUnsafeBytes { raw in
        guard let base = unsafe raw.baseAddress?.assumingMemoryBound(to: CChar.self) else {
          return 0
        }
        return language.withCString { cLang in
          outBuf.withUnsafeMutableBufferPointer { dst in
            Int(
              unsafe serena_mac_spell_guesses_utf8(
                base,
                utf8.count,
                cLang,
                dst.baseAddress,
                dst.count
              )
            )
          }
        }
      }
      guard written > 0 else { return [] }
      return Self.unpackNulSeparated(outBuf, byteCount: min(written, outBuf.count))
    #else
      _ = (word, language)
      return []
    #endif
  }

  public func learnWord(_ word: String) {
    let trimmed = word.trimmingASCIIWhitespace().lowercased()
    guard !trimmed.isEmpty else { return }
    lexicon.withLock { _ = $0.learned.insert(trimmed) }
  }

  public func ignoreWord(_ word: String) {
    let trimmed = word.trimmingASCIIWhitespace().lowercased()
    guard !trimmed.isEmpty else { return }
    lexicon.withLock { _ = $0.ignored.insert(trimmed) }
  }

  private static func unpackNulSeparated(_ buffer: [CChar], byteCount: Int) -> [String] {
    var result: [String] = []
    var start = 0
    while start < byteCount {
      var end = start
      while end < byteCount && buffer[end] != 0 {
        end += 1
      }
      if end > start {
        let bytes = buffer[start..<end].map { UInt8(bitPattern: $0) }
        result.append(String(decoding: bytes, as: UTF8.self))
      }
      start = end + 1
    }
    return result
  }
}

/// Cross-platform Linux spellcheck driver probing optional `libhunspell` via `dlopen` with an
/// always-available pure-Swift Damerau-Levenshtein dictionary fallback.
@safe
public final class LinuxSpellCheckDriver: SpellCheckDriver, Sendable {
  private struct State: Sendable {
    var learned: Set<String>
    var ignored: Set<String> = []
  }

  private let state: Mutex<State>
  private let hunspell: HunspellDynamicHandle?

  public init(customWords: Set<String> = [], useHunspell: Bool = true) {
    let normalized = Set(customWords.map { $0.lowercased() }.filter { !$0.isEmpty })
    self.state = Mutex(State(learned: normalized))
    self.hunspell = useHunspell ? HunspellDynamicHandle.tryOpenDefault() : nil
  }

  public var isUsingHunspell: Bool {
    hunspell != nil
  }

  public func check(_ text: String, language: String = "en") -> [MisspelledRange] {
    _ = language
    let tokens = Self.tokenizeWords(in: text)
    guard !tokens.isEmpty else { return [] }
    let (learned, ignored) = state.withLock { ($0.learned, $0.ignored) }
    var misspelled: [MisspelledRange] = []
    for token in tokens {
      let lower = token.word.lowercased()
      if learned.contains(lower) || ignored.contains(lower) { continue }
      if let hunspell {
        if hunspell.spell(token.word) { continue }
      } else if !token.word.unicodeScalars.allSatisfy(\.isASCII) {
        continue
      }
      if SpellLexicon.contains(lower, extraWords: learned) { continue }
      misspelled.append(token)
    }
    return misspelled
  }

  public func suggestions(for word: String, language: String = "en") -> [String] {
    _ = language
    let trimmed = word.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return [] }
    if let hunspell {
      let native = hunspell.suggest(trimmed)
      if !native.isEmpty { return native }
    }
    let learned = state.withLock { $0.learned }
    return SpellLexicon.suggest(for: trimmed, extraWords: learned)
  }

  public func learnWord(_ word: String) {
    let lower = word.trimmingASCIIWhitespace().lowercased()
    guard !lower.isEmpty else { return }
    state.withLock { _ = $0.learned.insert(lower) }
    hunspell?.addWord(word)
  }

  public func ignoreWord(_ word: String) {
    let lower = word.trimmingASCIIWhitespace().lowercased()
    guard !lower.isEmpty else { return }
    state.withLock { _ = $0.ignored.insert(lower) }
  }

  internal static func tokenizeWords(in text: String) -> [MisspelledRange] {
    var tokens: [MisspelledRange] = []
    var byteOffset = 0
    var wordStartByte: Int?
    var wordStartIdx: String.UnicodeScalarView.Index?
    let scalars = text.unicodeScalars
    var idx = scalars.startIndex

    while idx < scalars.endIndex {
      let scalar = scalars[idx]
      let scalarLen = scalar.utf8.count
      if scalar.properties.isAlphabetic {
        if wordStartByte == nil {
          wordStartByte = byteOffset
          wordStartIdx = idx
        }
      } else if let startByte = wordStartByte, let startIdx = wordStartIdx {
        let word = String(scalars[startIdx..<idx])
        tokens.append(MisspelledRange(byteRange: startByte..<byteOffset, word: word))
        wordStartByte = nil
        wordStartIdx = nil
      }
      byteOffset += scalarLen
      idx = scalars.index(after: idx)
    }
    if let startByte = wordStartByte, let startIdx = wordStartIdx {
      let word = String(scalars[startIdx..<scalars.endIndex])
      tokens.append(MisspelledRange(byteRange: startByte..<byteOffset, word: word))
    }
    return tokens
  }
}

/// Deterministic mock `SpellCheckDriver` for headless tests and UI verification.
public final class MockSpellCheckDriver: SpellCheckDriver, Sendable {
  private struct Storage: Sendable {
    var rules: [String: [String]]
    var learned: Set<String> = []
    var ignored: Set<String> = []
    var checkCallCount: Int = 0
  }

  private let storage: Mutex<Storage>

  public init(misspellings: [String: [String]] = [:]) {
    var normalized: [String: [String]] = [:]
    for (word, guesses) in misspellings {
      normalized[word.lowercased()] = guesses
    }
    self.storage = Mutex(Storage(rules: normalized))
  }

  public var checkCallCount: Int {
    storage.withLock { $0.checkCallCount }
  }

  public func setSuggestions(_ suggestions: [String], forMisspelling word: String) {
    storage.withLock { $0.rules[word.lowercased()] = suggestions }
  }

  public func check(_ text: String, language: String = "en") -> [MisspelledRange] {
    _ = language
    let tokens = LinuxSpellCheckDriver.tokenizeWords(in: text)
    return storage.withLock { current in
      current.checkCallCount += 1
      return tokens.filter { token in
        let lower = token.word.lowercased()
        if current.learned.contains(lower) || current.ignored.contains(lower) {
          return false
        }
        return current.rules[lower] != nil
      }
    }
  }

  public func suggestions(for word: String, language: String = "en") -> [String] {
    _ = language
    return storage.withLock { $0.rules[word.lowercased()] ?? [] }
  }

  public func learnWord(_ word: String) {
    let lower = word.lowercased()
    guard !lower.isEmpty else { return }
    storage.withLock { _ = $0.learned.insert(lower) }
  }

  public func ignoreWord(_ word: String) {
    let lower = word.lowercased()
    guard !lower.isEmpty else { return }
    storage.withLock { _ = $0.ignored.insert(lower) }
  }
}

/// High-level cross-platform spellchecking coordinator owning a `SpellCheckDriver` plus session
/// learned/ignored word sets.
public final class SpellCheckCenter: Sendable {
  private struct LocalWords: Sendable {
    var learned: Set<String> = []
    var ignored: Set<String> = []
  }

  public let driver: any SpellCheckDriver
  private let localWords = Mutex(LocalWords())

  public init(driver: any SpellCheckDriver) {
    self.driver = driver
  }

  /// Creates a `SpellCheckCenter` backed by the default OS driver (`MacSpellCheckDriver` on macOS,
  /// `LinuxSpellCheckDriver` on Linux and other platforms).
  public static func makeDefault() -> SpellCheckCenter {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return SpellCheckCenter(driver: MacSpellCheckDriver())
    #else
      return SpellCheckCenter(driver: LinuxSpellCheckDriver())
    #endif
  }

  public func check(_ text: String, language: String = "en") -> [MisspelledRange] {
    let raw = driver.check(text, language: language)
    let (learned, ignored) = localWords.withLock { ($0.learned, $0.ignored) }
    return raw.filter { span in
      let lower = span.word.lowercased()
      return !learned.contains(lower) && !ignored.contains(lower)
    }
  }

  public func suggestions(for word: String, language: String = "en") -> [String] {
    driver.suggestions(for: word, language: language)
  }

  public func learnWord(_ word: String) {
    let trimmed = word.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return }
    localWords.withLock { _ = $0.learned.insert(trimmed.lowercased()) }
    driver.learnWord(trimmed)
  }

  public func ignoreWord(_ word: String) {
    let trimmed = word.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return }
    localWords.withLock { _ = $0.ignored.insert(trimmed.lowercased()) }
    driver.ignoreWord(trimmed)
  }
}
