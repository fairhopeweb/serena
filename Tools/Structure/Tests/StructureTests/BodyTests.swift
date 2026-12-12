import Testing

@testable import Structure

@Suite struct BodyTests {
  private func body(_ lines: Int) -> String {
    "{\n" + String(repeating: "// }\n", count: lines - 2) + "}"
  }

  @Test(arguments: ["struct", "class", "enum", "protocol", "actor", "extension"])
  func typeBodies(_ keyword: String) throws {
    let source = "\(keyword) Small \(body(349))\n\(keyword) Big \(body(350))"
    let values = try BodyVisitor.inspect(source, path: "A.swift")
    let name = keyword == "extension" ? "extension" : "type"
    #expect(values == ["\(name) Big": 350])
  }

  @Test func callableBodies() throws {
    let source = """
      class Box {
        func small() \(body(79))
        init() \(body(80))
        deinit \(body(81))
        var value: Int \(body(82))
        subscript(index: Int) -> Int { get \(body(83)) }
        func run() {
          let note = "}"
          func nested() \(body(80))
        }
      }
      """
    let values = try BodyVisitor.inspect(source, path: "Box.swift")
    #expect(values["type Box / func small ( )"] == nil)
    #expect(values["type Box / init ( )"] == 80)
    #expect(values["type Box / deinit"] == 81)
    #expect(values["type Box / var value / get"] == 82)
    #expect(values["type Box / subscript ( index : Int ) -> Int / get"] == 83)
    #expect(values["type Box / func run ( )"] == 83)
    #expect(values["type Box / func run ( ) / func nested ( )"] == 80)
  }

  @Test func independentCeilings() throws {
    func sample(_ a: Int, _ b: Int) throws -> Inventory {
      let source = "func f() \(body(a))\nfunc f(_ x: Int) \(body(b))"
      return ["A.swift": try BodyVisitor.inspect(source, path: "A.swift")]
    }
    let original = try sample(100, 85)
    let improved = try sample(90, 79)
    let regressed = try sample(90, 86)
    #expect(growth(improved, above: original).isEmpty)
    #expect(growth(regressed, above: original).count == 1)
    #expect(growth(original, above: improved).count == 2)
  }

  @Test func declarationsSurviveSiblingEdits() throws {
    let small = "func f(_ value: String) {}"
    let big = "func f(_ value: Int) \(body(84))"
    let property = "var value: Int \(body(80))"
    func scan(_ members: [String], in name: String = "Box") throws -> [String: Int] {
      let source = "struct \(name) {\n" + members.joined(separator: "\n") + "\n}"
      return try BodyVisitor.inspect(source, path: "Box.swift")
    }
    let original = try scan([small, big, property])
    #expect(try scan([big, property]) == original)
    #expect(try scan([property, big, small, "func f() {}"]) == original)
    #expect(try scan([big, property], in: "Other") != original)
    #expect(try scan(["func f(_ value: String) \(body(84))", property]) != original)
    #expect(try scan([big, "var other: Int \(body(80))"]) != original)
  }

  @Test func distinctConformancesCannotShareCeilings() throws {
    func sample(_ p: Int, _ q: Int) throws -> Inventory {
      let source = "extension A: P \(body(p))\nextension A: Q \(body(q))"
      return ["A.swift": try BodyVisitor.inspect(source, path: "A.swift")]
    }
    let baseline = try sample(370, 360)
    let changed = try sample(340, 365)
    #expect(growth(changed, above: baseline) == ["A.swift: extension A : Q = 365 (ceiling 360)"])
    #expect(throws: Failure.self) { try Check.validate(changed, baseline: baseline, strict: false) }
  }

  @Test func identicalDeclarationsUseSizeOrder() throws {
    let large = "extension A \(body(370))"
    let small = "extension A \(body(360))"
    let expected = ["extension A": 370, "extension A #2": 360]
    for source in [large + "\n" + small, small + "\n" + large] {
      #expect(try BodyVisitor.inspect(source, path: "A.swift") == expected)
    }
  }

  @Test func annotations() throws {
    let source = """
      // @unchecked Sendable
      let note = "nonisolated(unsafe) @unchecked Sendable"
      #if os(Windows)
      struct Box: @unchecked /* reason */ Swift.Sendable {}
      #else
      @preconcurrency import Example
      class Box: @unchecked Sendable { nonisolated(unsafe) var value = 0 }
      #endif
      """
    let values = try BodyVisitor.inspect(source, path: "Box.swift")
    #expect(values == ["@unchecked": 2, "nonisolated(unsafe)": 1, "@preconcurrency": 1])
  }
}
