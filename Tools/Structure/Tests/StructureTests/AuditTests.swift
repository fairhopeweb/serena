import Testing

@testable import Structure

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite struct AuditTests {
  @Test func files() throws {
    var audit = Audit()
    let short = String(repeating: "//\r\n", count: 549)
    try audit.inspect(path: "short.swift", source: short)
    try audit.inspect(path: "long.swift", source: short + "//")
    try audit.inspect(path: "cap.swift", source: String(repeating: "\n", count: 800))
    #expect(audit.inventory == ["long.swift": ["lines": 550], "cap.swift": ["lines": 800]])
    #expect(audit.warnings.count == 2)
    #expect(throws: Failure.self) {
      try audit.inspect(path: "huge.swift", source: String(repeating: "\n", count: 801))
    }
    #expect(throws: Failure.self) { try audit.inspect(path: "broken.swift", source: "func {") }
  }

  @Test func widths() throws {
    var audit = Audit()
    let line = "//" + String(repeating: "字", count: 98)
    try audit.inspect(path: "A.swift", source: "\(line)\n\(line)1\n\(line)12")
    #expect(audit.inventory == ["A.swift": ["width #1": 102, "width #2": 101]])
  }

  @Test func folders() {
    var audit = Audit()
    for count in [35, 36, 50, 51] {
      audit.inspect(directory: "Folder\(count)", files: (0..<count).map { "A\($0).swift" })
    }
    #expect(audit.warnings.count == 3)
    #expect(audit.inventory == ["Folder51": ["files": 51]])
  }

  @Test func families() {
    var audit = Audit()
    audit.inspect(directory: "Sources/A", files: ["Box.swift", "Box+Index.swift", "Boxes.swift"])
    audit.inspect(
      directory: "Sources/B", files: ["Box+Storage.swift", "Foo+A.swift", "Foo+B.swift"])
    #expect(audit.inventory == ["Sources/A": ["family Box": 2], "Sources/B": ["family Foo": 2]])
  }

  @Test func ratchets() throws {
    let before = ["A.swift": ["@unchecked": 2], "B.swift": ["func f": 81]]
    let after = ["A.swift": ["@unchecked": 1]]
    try Check.validate(after, baseline: before, strict: false)
    try Check.validate(after, baseline: after, strict: true)
    #expect(throws: Failure.self) { try Check.validate(before, baseline: after, strict: false) }
    #expect(throws: Failure.self) { try Check.validate(after, baseline: before, strict: true) }
    #expect(growth(["B.swift": ["@unchecked": 1]], above: before).count == 1)
  }

  @Test func checkout() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    defer { try? manager.removeItem(atPath: root) }
    for folder in ["scripts", "Examples/.build", "Sources/Nested", "Tests"] {
      try manager.createDirectory(atPath: root + "/" + folder, withIntermediateDirectories: true)
    }
    func write(_ path: String, _ content: String) throws {
      try content.write(toFile: root + "/" + path, atomically: true, encoding: .utf8)
    }
    try write("Sources/Nested/A.swift", "class A: @unchecked Sendable {}")
    try write("Tests/A.swift", "struct A {}")
    try write("Examples/.build/broken.swift", "{")
    let audit = try Audit.scan(root: root)
    #expect(audit.fileCount == 2)
    #expect(audit.inventory == ["Sources/Nested/A.swift": ["@unchecked": 1]])
    let baseline = "scripts/structure-baseline.json"
    try write(baseline, #"{"Sources/Nested/A.swift":{"@unchecked":1}}"#)
    try write("prior.json", "{}")
    let args = [root, "--strict", "--against", root + "/prior.json"]
    #expect(throws: Failure.self) { try Check.run(arguments: args) }
    try write("prior.json", #"{"Sources/Nested/A.swift":{"@unchecked":2}}"#)
    try Check.run(arguments: args)
    try write(baseline, "{}")
    #expect(throws: Failure.self) { try Check.run(arguments: args) }
  }
}
