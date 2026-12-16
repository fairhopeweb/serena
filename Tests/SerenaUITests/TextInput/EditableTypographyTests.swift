import SerenaCore
import SerenaLayout
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

@Suite("Editable typography")
@AppActor
struct EditableTypographyTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Editable fields, prompts and masked values resolve font features like surrounding text")
  func explicitFonts() async throws {
    let font = Font.custom("Test Mono", size: 15).monospacedDigit().variation(.weight, 475)
    let root = VStack {
      Text("Label").font(font)
      TextField(controller: TextFieldController(), placeholder: "Search").font(font)
      TextEditor(controller: TextFieldController(text: "Editor")).font(font)
      SecureField("Code", controller: TextFieldController(text: "1")).font(font)
      TextEditor(controller: TextFieldController()).font(.custom("Fixed", fixedSize: 13))
    }.environment(\.textScale, 1.5)
    let host = await SerenaAppHost.start(root: root)
    let nodes = host.lowerDescriptor().children
    let source = try #require(nodes[0].text?.1)
    #expect(source.fontFamily == "Test Mono")
    #expect(source.fontSize == 22.5)
    for child in nodes[1...3] {
      let style = try #require(child.children.first?.text?.1)
      #expect(style.fontFamily == source.fontFamily)
      #expect(style.variationCoords == source.variationCoords)
      #expect(style.fontFeatures == source.fontFeatures)
      #expect(style.fontSize == source.fontSize)
    }
    #expect(nodes[1].children.first?.text?.1.color == Theme.light.palette.foregroundSubtle)
    #expect(nodes[3].children.first?.text?.0 == "•")
    #expect(nodes[4].children.first?.text?.1.fontSize == 13)
  }

  @Test("Empty, trailing and populated lines share one point-height contract at either scale")
  func lineMetrics() async throws {
    for scale: Float in [1, 2] {
      let empty = TextFieldController()
      let input = TextFieldController(text: "Height\n")
      let tall = TextFieldController(text: "Height\n")
      let big = TextFieldController(text: "Height\n")
      let root = VStack {
        TextEditor(controller: empty, lineHeight: 21).font(.custom("monospace", size: 14))
        TextEditor(controller: input, lineHeight: 21).font(.custom("monospace", size: 14))
        TextEditor(controller: tall, lineHeight: 27).font(.custom("monospace", size: 14))
        TextEditor(controller: big, lineHeight: 18).font(.custom("monospace", size: 26))
      }
      let host = await SerenaAppHost.start(root: root, width: 360, height: 500, scale: scale)
      _ = await host.commit()
      let blank = try #require(empty.caretRect(at: 0))
      let first = try #require(input.caretRect(at: 0))
      let second = try #require(input.caretRect(at: 7))
      let end = try #require(input.caretRect(at: 6))
      let zoom = try #require(big.caretRect(at: 6))
      #expect(blank.height == 21)
      #expect(first.height == 21)
      #expect(second.height == first.height)
      #expect(abs(second.y - first.y - 21) < 0.01)
      #expect(tall.caretRect(at: 0)?.height == 27)
      #expect(zoom.height > 26)
      #expect(zoom.x - first.x > 1.7 * (end.x - first.x))
    }
  }
}
