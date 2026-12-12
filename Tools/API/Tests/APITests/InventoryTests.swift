import Testing

@testable import API

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite
struct InventoryTests {
  @Test func explicitExports() throws {
    let source = """
      // @_exported public import Ignored
      public import Dependency
      @_exported public import UI
      @_exported public import struct Events.Key // exposed by UI
      """
    let exports = try Export.parse(source, file: "UI.swift")
    #expect(exports.map(\.module).sorted() == ["Events", "UI"])
    #expect(exports.compactMap(\.selection) == ["Key"])
    #expect(throws: Failure.self) {
      try Export.parse("#if os(macOS)\n@_exported public import UI\n#endif", file: "UI.swift")
    }
  }

  @Test func ignoreCommentedAndQuotedExports() throws {
    let source = ####"""
      /*
      /* nested */
      @_exported public import Commented
      */
      let example = """
      @_exported public import Quoted
      """
      let raw = ##"""
      @_exported public import Raw
      """##
      /* note */ @_exported public import /* note */ Live
      """####
    let exports = try Export.parse(source, file: "Exports.swift")
    #expect(exports.map(\.module) == ["Live"])
    #expect(throws: Failure.self) {
      try Export.parse("#if(os(Linux))\n@_exported public import UI\n#endif", file: "Exports.swift")
    }
  }

  @Test func selectiveMembersAndConstraints() throws {
    let graph = try makeGraph()
    let rows = try graph.rows(owner: "Events", selected: ["Key"])
    #expect(rows.count == 3)
    #expect(rows.contains { $0.contains("Key.code | swift.property public @AppActor var code") })
    #expect(rows.contains { $0.contains("Key | conformsTo Swift.Sendable") })
    #expect(rows.contains { $0.contains("macOS") })
    #expect(!rows.contains { $0.contains("Mouse") || $0.contains("file://") })
    #expect(throws: Failure.self) {
      try graph.rows(owner: "Events", selected: ["Absent"])
    }
    #expect(try graph.rows(owner: "Events").count == 4)
  }

  @Test func compareSignaturesAndRejectDifferentPlatforms() throws {
    let graph = try makeGraph()
    let environment = try graph.environment
    let records = try graph.rows(owner: "Events")
    let base = Snapshot(header: environment, records: records)
    let rows = try makeGraph(actor: "RenderActor").rows(owner: "Events")
    let changes = try base.changes(to: Snapshot(header: environment, records: rows))
    #expect(changes.count == 2)
    #expect(changes.contains { $0.hasPrefix("- ") && $0.contains("@AppActor") })
    #expect(changes.contains { $0.hasPrefix("+ ") && $0.contains("@RenderActor") })
    #expect(try base.changes(to: base).isEmpty)
    #expect(throws: Failure.self) {
      try base.changes(to: Snapshot(header: "different", records: records))
    }
  }

  private func makeGraph(actor: String = "AppActor") throws -> Graph {
    let data = """
      {
        "metadata": {"generator": "Swift", "formatVersion": {"major": 0}},
        "module": {"name": "Events", "platform": {"architecture": "arm64"}},
        "symbols": [
          {"identifier": {"precise": "key"}, "kind": {"identifier":"swift.struct"},
           "pathComponents": ["Key"], "accessLevel": "public", "location":{"uri":"file://a"},
           "declarationFragments": [{"spelling":"struct Key"}],
           "availability":[{"domain":"macOS","introduced":{"major":27}}]},
          {"identifier": {"precise": "code"}, "kind": {"identifier":"swift.property"},
           "pathComponents": ["Key","code"], "accessLevel": "public",
           "declarationFragments": [{"spelling":"@\(actor) var code: Int"}]},
          {"identifier": {"precise": "mouse"}, "kind": {"identifier":"swift.class"},
           "pathComponents": ["Mouse"], "accessLevel": "open",
           "declarationFragments": [{"spelling":"class Mouse"}]}
        ],
        "relationships": [
          {"kind":"conformsTo", "source":"key", "target":"send", "targetFallback":"Swift.Sendable"}
        ]
      }
      """
    return try JSONDecoder().decode(Graph.self, from: Data(data.utf8))
  }
}
