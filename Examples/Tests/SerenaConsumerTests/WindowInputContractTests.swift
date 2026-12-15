import Serena
import Testing

@AppActor
@Suite("Public desktop input")
struct WindowInputContractTests {
  @Test("An image offer uses the displayed drop target after scrolling")
  func scrolledDrop() async throws {
    var receipts: [Int] = []
    let root = ScrollView {
      VStack(spacing: 0) {
        ForEach(0..<3, id: \.self) { id in
          Text("Destination \(id)").frame(width: 160, height: 80)
            .onFileDrop(of: [.image]) { drop in
              if drop.payload.data(for: .gif) != nil { receipts.append(id) }
            }
        }
      }
    }.frame(width: 160, height: 80).id("destinations")
    let host = await SerenaAppHost.start(root: root, width: 160, height: 80)
    _ = try await host.commitAndRender(at: 0)
    let point = SIMD2<Float>(80, 40)
    let offer = FileDragEvent(position: point, kinds: [.image])
    let image = ClipboardPayload(representations: [.gif: Array("GIF89a".utf8)])
    let drop = FileDropEvent(payload: image, position: point)
    for row in 0..<3 {
      await host.setScrollOffset(forKey: "destinations", offset: SIMD2(0, Float(row * 80)))
      _ = try await host.renderFrame(at: Double(row + 1) / 60)
      try await host.dispatch(.fileDragHover(offer))
      try await host.dispatch(.fileDrop(drop))
    }
    #expect(receipts == [0, 1, 2])
  }

  @Test("Window handlers and clipboard payloads are available through the umbrella")
  func windowHandlers() async throws {
    var key: String?
    var flags: KeyModifiers = []
    let view = Text("Copy")
      .onWindowKeyDown(priority: .intercept) { event in
        key = event.unshiftedCharacter
        return true
      }
      .onModifiersChange { flags = $0 }
      .onWindowPointerDown { _ in .passThrough }
      .onScrollEvent { _ in .passThrough }
      .onContinuousHover(coordinateSpace: .global) { _ in }
      .osDraggable(.text("Example"))
      .onCopySelection { .plainText($0.text) }
    let host = await SerenaAppHost.start(root: view, width: 160, height: 80)
    _ = try await host.commitAndRender(at: 0)
    try await host.dispatch(.modifiersChanged(.meta))
    try await host.dispatch(.key(.init(code: .digit1, unshiftedCharacter: "&", modifiers: .meta)))
    #expect(key == "&")
    #expect(flags == .meta)
    let clipboard: any ClipboardStore = host.environment.clipboard
    let revision = clipboard.changeCount
    let original = ClipboardPayload(representations: [.rtf: Array("{\\rtf1 Serena}".utf8)])
    clipboard.write(original)
    #expect(clipboard.changeCount != revision)
    #expect(await clipboard.readFresh() == original)
  }
}
