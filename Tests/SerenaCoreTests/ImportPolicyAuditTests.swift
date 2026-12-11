import SerenaCore
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Repository Import Policy & Zero-Objective-C Audit")
struct ImportPolicyAuditTests {
  private static let repoRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  /// Apple / legacy frameworks banned across every module including macOS leaf targets.
  private static let globallyBannedModules: Set<String> = [
    "UIKit",
    "Cocoa",
    "CoreFoundation",
    "CoreText",
    "CoreAnimation",
    "Combine",
    "SwiftUI",
    "Dispatch",
    "ObjectiveC",
    "AVFoundation",
    "CoreMedia",
    "CoreVideo",
    "FoundationInternationalization",
    "FoundationNetworking",
    "FoundationXML",
  ]

  /// Platform-leaf Apple frameworks permitted strictly inside their assigned macOS leaf target
  /// behind `#if os(macOS)` / `#if canImport(...)` guards with non-public (`internal`/`private`)
  /// import visibility so zero Apple types leak across module boundaries.
  private static let leafAllowlist: [String: Set<String>] = [
    "SerenaMetal": ["Metal", "QuartzCore", "CoreGraphics"],
    "SerenaMacWindow": ["AppKit", "QuartzCore"],
    "SerenaMacShell": [
      "AppKit", "Carbon", "Security", "UniformTypeIdentifiers", "UserNotifications",
    ],
    "SerenaMacWebView": ["AppKit", "WebKit"],
  ]

  private static let cStdlibModules: Set<String> = [
    "Darwin", "Glibc", "Musl", "Android", "WinSDK", "ucrt", "WASILibc",
  ]

  private static let restrictedAppleModules: Set<String> = [
    "AppKit", "Metal", "QuartzCore", "CoreGraphics", "WebKit",
    "Carbon", "Security", "UniformTypeIdentifiers", "UserNotifications",
  ]

  @Test("Zero Objective-C (.m) or macOS stub (*_stub.c) files remain in Sources/")
  func zeroObjectiveCFilesInSources() throws {
    let sourcesDir = Self.repoRoot.appendingPathComponent("Sources")
    let files = try Self.collectFiles(under: sourcesDir)
    var violations: [String] = []
    for rel in files {
      if rel.hasSuffix(".m") || rel.hasSuffix(".mm") || rel.hasSuffix("_stub.c")
        || rel.contains("serena_mac_")
      {
        violations.append("Forbidden Objective-C / macOS C-stub file: Sources/\(rel)")
      }
    }
    #expect(violations.isEmpty, "\(violations.joined(separator: "\n"))")
  }

  @Test("All Sources/ and Examples/ Swift files satisfy import policy and portable Foundation")
  func swiftImportPolicyAudit() throws {
    var violations: [String] = []
    for rootName in ["Sources", "Examples"] {
      let dir = Self.repoRoot.appendingPathComponent(rootName)
      let files = try Self.collectFiles(under: dir).filter { $0.hasSuffix(".swift") }
      for rel in files {
        let fullRel = "\(rootName)/\(rel)"
        let url = dir.appendingPathComponent(rel)
        let text = try String(contentsOf: url, encoding: .utf8)
        let moduleName = rootName == "Sources" ? String(rel.split(separator: "/").first ?? "") : ""
        Self.auditFile(
          relativePath: fullRel,
          sourceModule: moduleName,
          contents: text,
          violations: &violations
        )
      }
    }
    #expect(violations.isEmpty, "\(violations.joined(separator: "\n"))")
  }

  @Test("Audit rejects banned frameworks, public leaf leaks, negated guards, and semicolon tricks")
  func importPolicyNegativeCases() {
    let cases: [(module: String, code: String, expectedFragment: String)] = [
      ("SerenaCore", "import CoreFoundation", "forbidden framework import"),
      ("SerenaMacWindow", "#if os(macOS)\ninternal import Cocoa\n#endif", "forbidden framework"),
      ("SerenaMacWindow", "#if os(macOS)\npublic import AppKit\n#endif", "non-public"),
      ("SerenaMacShell", "#if os(macOS)\npackage import Security\n#endif", "non-public"),
      ("SerenaMacWebView", "#if os(macOS)\n@_exported import WebKit\n#endif", "non-public"),
      ("SerenaUI", "#if os(macOS)\ninternal import AppKit\n#endif", "restricted"),
      ("SerenaMacWindow", "#if os(macOS) || os(Linux)\ninternal import AppKit\n#endif", "guarded"),
      ("SerenaMacWindow", "#if !canImport(AppKit)\ninternal import AppKit\n#endif", "guarded"),
      ("SerenaUI", "let x = 1; import AppKit", "restricted"),
      ("SerenaCore", "import Foundation", "bare import Foundation"),
    ]
    for entry in cases {
      var violations: [String] = []
      Self.auditFile(
        relativePath: "Sources/\(entry.module)/Sample.swift",
        sourceModule: entry.module,
        contents: entry.code,
        violations: &violations
      )
      #expect(
        violations.contains { $0.contains(entry.expectedFragment) },
        "Expected '\(entry.expectedFragment)' for \(entry.code), got: \(violations)"
      )
    }
  }

  private enum GuardKind {
    case feIf
    case feElse
    case platformGuard(String)
    case other
  }

  private struct ParsedImport {
    let module: String
    let isPublicOrPackage: Bool
    let isExported: Bool
  }

  private static func auditFile(
    relativePath: String,
    sourceModule: String,
    contents: String,
    violations: inout [String]
  ) {
    var inBlockComment = 0
    var inMultilineString = false
    var guardStack: [GuardKind] = []
    let lines = contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)

    for (index, rawLine) in lines.enumerated() {
      let lineNumber = index + 1
      let stripped = Self.stripCommentsAndMultiline(
        String(rawLine),
        inBlockComment: &inBlockComment,
        inMultilineString: &inMultilineString
      )
      let trimmed = stripped.trimmingASCIIWhitespace()
      Self.updateGuardStack(trimmed: trimmed, stack: &guardStack)

      if sourceModule == "SerenaUI" && Self.containsWord("unsafe", in: trimmed) {
        violations.append(
          "\(relativePath):\(lineNumber): SerenaUI must stay free of `unsafe` expressions"
        )
      }

      for statement in Self.splitStatements(trimmed) {
        guard let parsed = Self.parseImport(from: statement) else { continue }
        let rootModule = String(parsed.module.split(separator: ".").first ?? "")

        if sourceModule == "SerenaUI" && Self.cStdlibModules.contains(rootModule) {
          violations.append(
            "\(relativePath):\(lineNumber): SerenaUI must not import C stdlib \(rootModule)"
          )
          continue
        }

        if Self.globallyBannedModules.contains(rootModule) {
          violations.append(
            "\(relativePath):\(lineNumber): forbidden framework import: \(statement)"
          )
          continue
        }

        if rootModule == "Foundation" {
          let insideFEElse = guardStack.contains {
            if case .feElse = $0 { return true }
            return false
          }
          if !insideFEElse {
            violations.append(
              "\(relativePath):\(lineNumber): bare import Foundation; "
                + "guard with #if canImport(FoundationEssentials) ... #else"
            )
          }
          continue
        }

        if Self.restrictedAppleModules.contains(rootModule) {
          let allowed = Self.leafAllowlist[sourceModule]?.contains(rootModule) ?? false
          if !allowed {
            violations.append(
              "\(relativePath):\(lineNumber): import \(rootModule) is restricted to "
                + "its designated macOS leaf target"
            )
          } else if parsed.isPublicOrPackage || parsed.isExported {
            violations.append(
              "\(relativePath):\(lineNumber): leaf import \(rootModule) must be non-public "
                + "(internal/private) without @_exported"
            )
          } else if !Self.hasValidPlatformGuard(for: rootModule, in: guardStack) {
            violations.append(
              "\(relativePath):\(lineNumber): import \(rootModule) must be guarded by "
                + "#if os(macOS) or #if canImport(\(rootModule))"
            )
          }
        }
      }
    }
  }

  private static func containsWord(_ word: String, in text: String) -> Bool {
    let haystack = Array(text.utf8)
    let needle = Array(word.utf8)
    guard needle.count <= haystack.count else { return false }
    func isIdent(_ b: UInt8) -> Bool {
      (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
        || (b >= 0x30 && b <= 0x39) || b == 0x5F
    }
    var i = 0
    while i <= haystack.count - needle.count {
      var matched = true
      for j in 0..<needle.count where haystack[i + j] != needle[j] {
        matched = false
        break
      }
      if matched {
        let leftOK = i == 0 || !isIdent(haystack[i - 1])
        let rightIdx = i + needle.count
        let rightOK = rightIdx == haystack.count || !isIdent(haystack[rightIdx])
        if leftOK && rightOK { return true }
      }
      i += 1
    }
    return false
  }

  private static func hasValidPlatformGuard(for module: String, in stack: [GuardKind]) -> Bool {
    for entry in stack {
      if case .platformGuard(let condition) = entry,
        Self.conditionGuaranteesPlatform(condition, module: module)
      {
        return true
      }
    }
    return false
  }

  /// Every `||` disjunct must independently guarantee macOS/iOS or `canImport(module)` without
  /// negation so `#if os(macOS) || os(Linux)` and `#if !canImport(AppKit)` are rejected.
  private static func conditionGuaranteesPlatform(_ rawExpr: String, module: String) -> Bool {
    let disjuncts = Self.splitTopLevel(rawExpr, separator: "||")
    guard !disjuncts.isEmpty else { return false }
    for disjunct in disjuncts {
      let conjuncts = Self.splitTopLevel(disjunct, separator: "&&")
      let hasPositiveMatch = conjuncts.contains { atom in
        let cleaned = Self.stripOuterParens(atom)
        if cleaned.hasPrefix("!") { return false }
        return cleaned == "os(macOS)" || cleaned == "canImport(\(module))"
      }
      if !hasPositiveMatch {
        return false
      }
    }
    return true
  }

  private static func stripOuterParens(_ input: String) -> String {
    var s = input.trimmingASCIIWhitespace()
    while s.hasPrefix("(") && s.hasSuffix(")") {
      var depth = 0
      var wrapsWhole = true
      for (i, ch) in s.enumerated() {
        if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 }
        if depth == 0 && i < s.count - 1 {
          wrapsWhole = false
          break
        }
      }
      guard wrapsWhole else { break }
      s = String(s.dropFirst().dropLast()).trimmingASCIIWhitespace()
    }
    return s
  }

  private static func splitTopLevel(_ input: String, separator: String) -> [String] {
    let chars = Array(input)
    let sep = Array(separator)
    var out: [String] = []
    var current = ""
    var depth = 0
    var i = 0
    while i < chars.count {
      if chars[i] == "(" {
        depth += 1
        current.append(chars[i])
        i += 1
      } else if chars[i] == ")" {
        depth = max(0, depth - 1)
        current.append(chars[i])
        i += 1
      } else if depth == 0 && i + sep.count <= chars.count
        && Array(chars[i..<(i + sep.count)]) == sep
      {
        out.append(current.trimmingASCIIWhitespace())
        current = ""
        i += sep.count
      } else {
        current.append(chars[i])
        i += 1
      }
    }
    let tail = current.trimmingASCIIWhitespace()
    if !tail.isEmpty { out.append(tail) }
    return out
  }

  private static func updateGuardStack(trimmed: String, stack: inout [GuardKind]) {
    if trimmed.hasPrefix("#if ") {
      stack.append(Self.classifyCondition(String(trimmed.dropFirst(4))))
    } else if trimmed.hasPrefix("#elseif "), !stack.isEmpty {
      stack[stack.count - 1] = Self.classifyCondition(String(trimmed.dropFirst(8)))
    } else if trimmed == "#else", !stack.isEmpty {
      if case .feIf = stack[stack.count - 1] {
        stack[stack.count - 1] = .feElse
      } else {
        stack[stack.count - 1] = .other
      }
    } else if trimmed == "#endif", !stack.isEmpty {
      stack.removeLast()
    }
  }

  private static func classifyCondition(_ expr: String) -> GuardKind {
    let clean = expr.trimmingASCIIWhitespace()
    if clean == "canImport(FoundationEssentials)" {
      return .feIf
    }
    if clean.contains("os(macOS)") || clean.contains("canImport(") {
      return .platformGuard(clean)
    }
    return .other
  }

  private static func splitStatements(_ line: String) -> [String] {
    var result: [String] = []
    var current = ""
    var inString = false
    var escaped = false
    for ch in line {
      if inString {
        current.append(ch)
        if escaped {
          escaped = false
        } else if ch == "\\" {
          escaped = true
        } else if ch == "\"" {
          inString = false
        }
      } else if ch == "\"" {
        inString = true
        current.append(ch)
      } else if ch == ";" {
        let part = current.trimmingASCIIWhitespace()
        if !part.isEmpty { result.append(part) }
        current = ""
      } else {
        current.append(ch)
      }
    }
    let tail = current.trimmingASCIIWhitespace()
    if !tail.isEmpty { result.append(tail) }
    return result
  }

  private static func parseImport(from statement: String) -> ParsedImport? {
    let tokens = statement.split(whereSeparator: { $0 == " " || $0 == "\t" })
    var idx = 0
    var isExported = false
    while idx < tokens.count && tokens[idx].hasPrefix("@") {
      if tokens[idx] == "@_exported" { isExported = true }
      idx += 1
    }
    var isPublicOrPackage = false
    let modifiers: Set<Substring> = ["public", "package", "internal", "private", "fileprivate"]
    if idx < tokens.count && modifiers.contains(tokens[idx]) {
      isPublicOrPackage = tokens[idx] == "public" || tokens[idx] == "package"
      idx += 1
    }
    guard idx < tokens.count && tokens[idx] == "import" else { return nil }
    idx += 1
    let kinds: Set<Substring> = [
      "typealias", "struct", "class", "enum", "protocol", "let", "var", "func",
    ]
    if idx < tokens.count && kinds.contains(tokens[idx]) {
      idx += 1
    }
    guard idx < tokens.count else { return nil }
    let cleaned = tokens[idx].prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }
    guard !cleaned.isEmpty else { return nil }
    return ParsedImport(
      module: String(cleaned),
      isPublicOrPackage: isPublicOrPackage,
      isExported: isExported
    )
  }

  private static func stripCommentsAndMultiline(
    _ line: String,
    inBlockComment: inout Int,
    inMultilineString: inout Bool
  ) -> String {
    let bytes = Array(line.utf8)
    let count = bytes.count
    var out: [UInt8] = []
    out.reserveCapacity(count)
    var i = 0
    while i < count {
      if inMultilineString {
        if i + 2 < count && bytes[i] == 0x22 && bytes[i + 1] == 0x22 && bytes[i + 2] == 0x22 {
          inMultilineString = false
          i += 3
        } else {
          i += 1
        }
      } else if inBlockComment > 0 {
        if i + 1 < count && bytes[i] == 0x2F && bytes[i + 1] == 0x2A {
          inBlockComment += 1
          i += 2
        } else if i + 1 < count && bytes[i] == 0x2A && bytes[i + 1] == 0x2F {
          inBlockComment -= 1
          i += 2
        } else {
          i += 1
        }
      } else {
        if i + 1 < count && bytes[i] == 0x2F && bytes[i + 1] == 0x2F { break }
        if i + 1 < count && bytes[i] == 0x2F && bytes[i + 1] == 0x2A {
          inBlockComment += 1
          i += 2
        } else if i + 2 < count && bytes[i] == 0x22 && bytes[i + 1] == 0x22
          && bytes[i + 2] == 0x22
        {
          inMultilineString = true
          i += 3
        } else {
          out.append(bytes[i])
          i += 1
        }
      }
    }
    return String(decoding: out, as: UTF8.self)
  }

  private static func collectFiles(under root: URL) throws -> [String] {
    var result: [String] = []
    let fm = FileManager.default
    let rootPath = root.standardizedFileURL.path
    guard fm.fileExists(atPath: rootPath) else { return [] }
    let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    var stack: [String] = [rootPath]
    while let current = stack.popLast() {
      let names = try fm.contentsOfDirectory(atPath: current)
      for name in names where !name.hasPrefix(".") {
        let full = current.hasSuffix("/") ? current + name : current + "/" + name
        let attrs = try fm.attributesOfItem(atPath: full)
        if (attrs[.type] as? FileAttributeType) == .typeDirectory {
          stack.append(full)
        } else if full.hasPrefix(prefix) {
          result.append(String(full.dropFirst(prefix.count)))
        }
      }
    }
    return result.sorted()
  }
}
