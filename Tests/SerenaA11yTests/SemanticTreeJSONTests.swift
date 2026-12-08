import SerenaA11y
import SerenaCore
import SerenaLayout
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("SemanticTreeJSON Foundation Round-Trip")
struct SemanticTreeJSONFoundationTests {
  private struct DecodedBounds: Decodable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
  }

  private struct DecodedSelection: Decodable, Equatable {
    let start: Int
    let end: Int
  }

  private struct DecodedNode: Decodable {
    let id: UInt64
    let role: String
    let key: String?
    let label: String?
    let value: String?
    let description: String?
    let bounds: DecodedBounds?
    let states: [String]?
    let actions: [String]?
    let liveRegion: String?
    let setIndex: Int?
    let setSize: Int?
    let textSelection: DecodedSelection?
    let provenance: String?
    let children: [DecodedNode]?
    let childIDs: [UInt64]?
  }

  private struct DecodedTreePayload: Decodable {
    let rootID: UInt64
    let focusedID: UInt64?
    let tree: DecodedNode?
  }

  private struct DecodedDiffPayload: Decodable {
    let rootChanged: Bool
    let newRootID: UInt64
    let focusChanged: Bool
    let newFocusedID: UInt64?
    let added: [DecodedNode]
    let updated: [DecodedNode]
    let removed: [UInt64]
  }

  @Test("SemanticTreeJSON.encode round-trips through JSONDecoder with control chars and slashes")
  func encodeRoundTripWithEscapingAndSanitization() throws {
    let specialLabel = "Save/Export \"A\"\\B\n\t\r\u{0000}\u{0008}\u{000C}\u{001F}"
    let prov = SourceProvenance(fileID: "Module/Path/View.swift", line: 12, column: 4)
    let child = SemanticNode(
      id: 2,
      key: "btn/save",
      role: .button,
      label: specialLabel,
      value: "v1/2",
      description: "Desc\u{0007}",
      bounds: LayoutRect(x: .nan, y: -0.0, width: 120.25, height: .infinity),
      states: [.focusable],
      supportedActions: [.press, .custom("export/csv")],
      liveRegion: .assertive,
      setIndex: 2,
      setSize: 5,
      textSelection: 1..<4,
      provenance: prov
    )
    let root = SemanticNode(
      id: 1,
      role: .window,
      label: "Root",
      provenance: prov,
      children: [2]
    )
    let tree = SemanticTree(rootID: 1, focusedID: 2, nodeList: [root, child])

    let json = SemanticTreeJSON.encode(tree, includeProvenance: true, includeBounds: true)
    #expect(json.contains("Module/Path/View.swift:12:4"))
    #expect(!json.contains("\\/"))

    let decoded = try JSONDecoder().decode(DecodedTreePayload.self, from: Data(json.utf8))
    #expect(decoded.rootID == 1)
    #expect(decoded.focusedID == 2)
    let decodedChild = try #require(decoded.tree?.children?.first)
    #expect(decodedChild.id == 2)
    #expect(decodedChild.key == "btn/save")
    #expect(decodedChild.label == specialLabel)
    #expect(decodedChild.value == "v1/2")
    #expect(decodedChild.description == "Desc\u{0007}")
    #expect(decodedChild.bounds == DecodedBounds(x: 0, y: 0, width: 120.25, height: 0))
    #expect(decodedChild.states == ["focusable", "focused"])
    #expect(decodedChild.actions == ["press", "custom:export/csv"])
    #expect(decodedChild.liveRegion == "assertive")
    #expect(decodedChild.setIndex == 2)
    #expect(decodedChild.setSize == 5)
    #expect(decodedChild.textSelection == DecodedSelection(start: 1, end: 4))
    #expect(decodedChild.provenance == "Module/Path/View.swift:12:4")
  }

  @Test("SemanticTreeJSON.encodeDiff round-trips through JSONDecoder cleanly")
  func encodeDiffRoundTrip() throws {
    let prov = SourceProvenance(fileID: "App/Diff.swift", line: 7, column: 2)
    let treeA = SemanticTree(
      rootID: 1,
      focusedID: 2,
      nodeList: [
        SemanticNode(id: 1, role: .window, provenance: prov, children: [2]),
        SemanticNode(id: 2, role: .button, label: "A", provenance: prov),
      ]
    )
    let treeB = SemanticTree(
      rootID: 1,
      focusedID: 3,
      nodeList: [
        SemanticNode(id: 1, role: .window, provenance: prov, children: [3]),
        SemanticNode(id: 3, role: .button, label: "B\u{000B}C", provenance: prov),
      ]
    )
    let diff = SemanticTreeDiff.diff(from: treeA, to: treeB)
    let json = SemanticTreeJSON.encodeDiff(diff, includeProvenance: true, includeBounds: false)
    let decoded = try JSONDecoder().decode(DecodedDiffPayload.self, from: Data(json.utf8))
    #expect(!decoded.rootChanged)
    #expect(decoded.newRootID == 1)
    #expect(decoded.focusChanged)
    #expect(decoded.newFocusedID == 3)
    #expect(decoded.added.map(\.id) == [3])
    #expect(decoded.added.first?.label == "B\u{000B}C")
    #expect(decoded.updated.map(\.id) == [1])
    #expect(decoded.updated.first?.childIDs == [3])
    #expect(decoded.removed == [2])
  }
}
