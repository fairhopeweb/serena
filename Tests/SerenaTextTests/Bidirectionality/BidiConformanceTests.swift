import SerenaCore
import Testing

@testable import SerenaText

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("UAX #9 • Unicode 17.0.0")
struct BidiConformanceTests {
  @Test("Pinned BidiCharacterTest examples: brackets, overrides, isolates, NSM, and X9")
  func pinnedExamples() throws {
    // BidiCharacterTest-17.0.0.txt, original rows. See docs/licenses/UNICODE-LICENSE.txt.
    let data = """
      0627 0628 062C 0020 0062 006F 006F 006B 0028 0073 0029;\
      0;0;1 1 1 0 0 0 0 0 0 0 0;2 1 0 3 4 5 6 7 8 9 10
      0627 0628 062C 0020 0062 006F 006F 006B 0028 0073 0029;\
      1;1;1 1 1 1 2 2 2 2 2 2 2;4 5 6 7 8 9 10 3 2 1 0
      202E 0061 202A 0062 202C 2066 0063 2069 202A 0064 202C 0065 202C;\
      2;0;x 1 x 2 x 1 2 1 x 2 x 1 x;11 9 7 6 5 3 1
      202D 0661 202B 0662 202C 2068 0663 2069 202B 0664 202C 0665 202C;\
      0;0;x 2 x 4 x 2 6 2 x 4 x 2 x;1 3 5 6 7 9 11
      202A 05D0 0028 05D1 202C 202D 0029;2;1;x 3 3 3 x x 2;3 2 1 6
      202B 0061 0028 0062 202C 202E 0029;2;0;x 2 2 2 x x 1;6 1 2 3
      0061 0028 0062 0029 0331;1;1;2 2 2 2 2;0 1 2 3 4
      05D0 0028 0332 05D1 0029 0333;0;0;1 1 1 1 1 1;5 4 3 2 1 0
      0661 0028 0662 0029 0331;0;0;2 1 2 1 1;4 3 2 1 0
      """
    let count = try checkCharacters(data)
    #expect(count == 9)
  }

  @Test("Pinned BidiTest weak types in every requested direction")
  func pinnedClasses() throws {
    // BidiTest-17.0.0.txt lines 76084–76099. See docs/licenses/UNICODE-LICENSE.txt.
    let data = """
      @Levels: 1 2 2
      @Reorder: 1 2 0
      R L L; 5
      R L EN; 5
      R L AN; 5
      R L NSM; 5
      R EN L; 5
      R EN EN; 7
      R EN ET; 7
      R EN AN; 7
      R EN NSM; 7
      R ET EN; 7
      R AN L; 5
      R AN EN; 7
      R AN AN; 7
      R AN NSM; 7
      """
    let count = try checkClasses(data)
    #expect(count == 36)
  }

  @Test(
    "Complete Unicode 17.0.0 corpora when SERENA_BIDI_UCD is staged",
    .enabled(if: SerenaConfiguration.environmentVariable("SERENA_BIDI_UCD") != nil)
  )
  func completeCorpora() throws {
    let path = try #require(SerenaConfiguration.environmentVariable("SERENA_BIDI_UCD"))
    let root = URL(fileURLWithPath: path, isDirectory: true)
    let chars = try String(
      contentsOf: root.appendingPathComponent("BidiCharacterTest.txt"), encoding: .utf8)
    let classes = try String(
      contentsOf: root.appendingPathComponent("BidiTest.txt"), encoding: .utf8)
    try #require(chars.hasPrefix("# BidiCharacterTest-17.0.0.txt"))
    try #require(classes.hasPrefix("# BidiTest-17.0.0.txt"))
    let rows = try checkCharacters(chars)
    let combinations = try checkClasses(classes)
    #expect(rows == 91_707)
    #expect(combinations == 770_241)
  }

  private struct Failure: Error {
    let line: String
    let mode: BaseDirection
    let actualBase: UInt8
    let actualLevels: [UInt8?]
    let actualOrder: [Int]
  }

  private func checkCharacters(_ data: String) throws -> Int {
    var count = 0
    for line in data.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
      let fields = line.split(separator: ";", omittingEmptySubsequences: false)
      let scalars = fields[0].split(separator: " ").map { Unicode.Scalar(UInt32($0, radix: 16)!)! }
      let mode = [BaseDirection.ltr, .rtl, .auto][Int(fields[1])!]
      let levels = fields[3].split(separator: " ").map { UInt8($0) }
      let order = fields[4].split(separator: " ").map { Int($0)! }
      try check(line, scalars, mode, UInt8(fields[2]), levels, order)
      count += 1
    }
    return count
  }

  private func checkClasses(_ data: String) throws -> Int {
    let representative: [Substring: Unicode.Scalar] = [
      "L": "a", "R": "א", "AL": "ب", "EN": "1", "ES": "+", "ET": "$", "AN": "١", "CS": ",",
      "NSM": "\u{0300}", "BN": "\u{00AD}", "B": "\n", "S": "\t", "WS": " ", "ON": "!",
      "LRE": "\u{202A}", "RLE": "\u{202B}", "LRO": "\u{202D}", "RLO": "\u{202E}",
      "PDF": "\u{202C}", "LRI": "\u{2066}", "RLI": "\u{2067}", "FSI": "\u{2068}",
      "PDI": "\u{2069}",
    ]
    var count = 0
    var levels: [UInt8?] = []
    var order: [Int] = []
    for line in data.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
      let fields = line.split { $0.isWhitespace || $0 == ";" }
      switch fields.first {
      case "@Levels:": levels = fields.dropFirst().map { UInt8($0) }
      case "@Reorder:": order = fields.dropFirst().map { Int($0)! }
      default:
        let mask = Int(fields.last!, radix: 16)!
        let scalars = fields.dropLast().map { representative[$0]! }
        for mode in [BaseDirection.auto, .ltr, .rtl] where mask & (1 << mode.rawValue) != 0 {
          try check(line, scalars, mode, nil, levels, order)
          count += 1
        }
      }
    }
    return count
  }

  private func check(
    _ line: Substring, _ scalars: [Unicode.Scalar], _ mode: BaseDirection,
    _ base: UInt8?, _ levels: [UInt8?], _ order: [Int]
  ) throws {
    let paragraph = BidiParagraph(scalars, requested: mode)
    var units = scalars.indices.map { paragraph[$0] }
    BidiUnit.resetLine(&units)
    let actualLevels = units.map { $0.original.removed ? nil : $0.level }
    let kept = units.indices.filter { !units[$0].original.removed }
    let actualOrder = BidiUnit.visualOrder(kept.map { units[$0] }).map { kept[$0] }
    if actualLevels != levels || actualOrder != order || (base != nil && paragraph.base != base) {
      throw Failure(
        line: String(line), mode: mode, actualBase: paragraph.base,
        actualLevels: actualLevels, actualOrder: actualOrder)
    }
  }
}
