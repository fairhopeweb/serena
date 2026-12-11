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

  @Test("SemanticTreeJSON formats UTF-8 scalars and fractional floats accurately")
  func utf8AndFloatFormattingEdgeCases() throws {
    let node = SemanticNode(
      id: 1,
      role: .text,
      label: "日本語 🚀 café",
      bounds: LayoutRect(x: 1.005, y: 1.05, width: -1.025, height: 1.5)
    )
    let tree = SemanticTree(rootID: 1, nodeList: [node])
    let json = SemanticTreeJSON.encode(tree, includeProvenance: false, includeBounds: true)
    #expect(json.contains("\"x\":1.005"))
    #expect(json.contains("\"y\":1.05"))
    #expect(json.contains("\"width\":-1.025"))
    #expect(json.contains("\"height\":1.5"))

    let decoded = try JSONDecoder().decode(DecodedTreePayload.self, from: Data(json.utf8))
    #expect(decoded.tree?.label == "日本語 🚀 café")
    #expect(decoded.tree?.bounds == DecodedBounds(x: 1.005, y: 1.05, width: -1.025, height: 1.5))
  }
}
