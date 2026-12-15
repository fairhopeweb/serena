import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Synchronization
import Testing

@testable import SerenaHost

#if os(macOS)
  @testable import SerenaMacShell
#endif

@Suite("Platform clipboard and OS drag routing")
struct InputClipboardDropSpikeTests {
  @Test("Every supported MIME survives canonicalization without transcoding")
  func formats() async {
    let clipboard = MemoryClipboard()
    let types: [ClipboardMIME] = [.plainText, .html, .rtf, .rtfd, .png, .jpeg, .gif, .uriList]
    var payload = ClipboardPayload()
    for (index, type) in types.enumerated() {
      #expect(ClipboardMIME(mimeString: type.mimeString) == type)
      payload.set([UInt8(index), 0, 255], for: type)
    }
    clipboard.write(payload)
    #expect(await clipboard.readFresh() == payload)
    #expect(clipboard.changeCount == 1)
    clipboard.clear()
    #expect(clipboard.read().isEmpty)
    #expect(clipboard.changeCount == 2)
  }

  @Test("Clipboard data proc table resolves the five required SDL symbols")
  func clipboardABI() {
    let loader = SDL3DynamicLoader()
    guard loader.isAvailable else {
      #if BundledSDL3 && (os(macOS) || os(Linux) || os(Windows))
        Issue.record("Bundled SDL3 failed to load")
      #endif
      return
    }
    for name in [
      "SDL_GetClipboardData", "SDL_SetClipboardData", "SDL_HasClipboardData",
      "SDL_GetClipboardMimeTypes", "SDL_ClearClipboardData",
    ] {
      #expect(loader.hasSymbol(name))
    }
    #expect(loader.probeResult.procTable?.hasClipboardData == true)
  }

  @Test("Empty completion and focus loss leave exactly once, with no stale payload")
  func cancelledDrops() {
    var translator = SDL3EventTranslator(activeWindowID: 1)
    _ = translator.translate(.dropBegin())
    let hover = translator.translate(.dropPosition(x: 10, y: 20))
    guard case .fileDragHover(let event) = hover.events.first else {
      Issue.record("Missing drag hover")
      return
    }
    #expect(event.position == [10, 20])
    #expect(translator.translate(.dropComplete()).events == [.fileDragLeave])
    #expect(translator.translate(.dropComplete()).events.isEmpty)
    _ = translator.translate(.dropBegin())
    _ = translator.translate(.dropFile(path: "cancelled"))
    #expect(translator.translate(.windowFocusLost()).events.first == .fileDragLeave)
    #expect(translator.translate(.dropComplete()).events.isEmpty)
    translator.nativeMacDropBridgeActive = true
    #expect(translator.translate(.dropFile(path: "duplicate")).events.isEmpty)
  }

  @Test("Only the hovered sibling receives each drop and focus loss clears its binding")
  @AppActor
  func siblings() async throws {
    var left = false
    var right = false
    var receipts: [String] = []
    let session = try await HeadlessSession(width: 240, height: 80) {
      HStack(spacing: 0) {
        Text("Left").frame(width: 100, height: 64).id("left")
          .onFileDrop(isTargeted: Binding(get: { left }, set: { left = $0 })) { _ in
            receipts.append("left")
          }
        Text("Right").frame(width: 100, height: 64).id("right")
          .onFileDrop(isTargeted: Binding(get: { right }, set: { right = $0 })) { drop in
            receipts.append(contentsOf: drop.paths)
          }
      }
    }
    let host = session.host
    let a = try #require(host.layoutRect(forKey: "left"))
    let b = try #require(host.layoutRect(forKey: "right"))
    let first = SIMD2(a.x + a.width / 2, a.y + a.height / 2)
    let second = SIMD2(b.x + b.width / 2, b.y + b.height / 2)
    try await host.dispatch(.fileDragHover(.init(position: first)))
    #expect(left && !right)
    try await host.dispatch(.fileDragHover(.init(position: second)))
    #expect(!left && right)
    try await host.dispatch(.fileDrop(.init(paths: ["right.txt"], position: second)))
    #expect(receipts == ["right.txt"])
    #expect(!left && !right)
    try await host.dispatch(.fileDragHover(.init(position: first, kinds: [.text])))
    #expect(!left && !right)
    try await host.dispatch(.fileDragHover(.init(position: first)))
    try await host.dispatch(.fileDragLeave)
    #expect(!left && !right)
    try await host.dispatch(.fileDragHover(.init(position: first)))
    try await host.dispatch(.focusChange(false))
    #expect(!left && !right)
  }

  private final class DragRecorder: NativeDropBridge {
    let offers = Mutex<[OSDragPayload]>([])
    func beginDrag(_ payload: OSDragPayload) { offers.withLock { $0.append(payload) } }
    func close() {}
  }

  @Test("OS drags start once after primary movement, and cancel on release")
  @AppActor
  func outbound() async throws {
    let recorder = DragRecorder()
    let session = try await HeadlessSession {
      Text("Drag").id("source").osDraggable(.text("Serena"))
    }
    let host = session.host
    host.nativeDropBridge = recorder
    let frame = try #require(host.layoutRect(forKey: "source"))
    let start = SIMD2(frame.x + 2, frame.y + 2)
    try await host.dispatch(.pointer(.init(position: start, phase: .down)))
    try await host.dispatch(.pointer(.init(position: start + [1, 1], phase: .moved)))
    #expect(recorder.offers.withLock { $0.isEmpty })
    try await host.dispatch(.pointer(.init(position: start + [12, 1], phase: .moved)))
    try await host.dispatch(.pointer(.init(position: start + [24, 1], phase: .moved)))
    try await host.dispatch(.pointer(.init(position: start, phase: .up)))
    #expect(recorder.offers.withLock { $0 } == [.text("Serena")])
  }

  @Test("Editable selection serializer receives UTF-8 ranges and shares the environment store")
  @AppActor
  func serializeCopy() async throws {
    let field = TextFieldController(text: "café")
    let session = try await HeadlessSession {
      TextField("Text", controller: field).id("editor").onCopySelection { selection in
        #expect(selection.segments.map(\.range) == [0..<5])
        var data = ClipboardPayload.plainText(selection.text)
        data.setString("<b>\(selection.text)</b>", for: .html)
        return data
      }
    }
    let host = session.host
    #expect(await host.invokeSemanticAction(.focus, on: "editor"))
    for key in [KeyCode.a, .c, .x] {
      try await host.dispatch(.key(.init(code: key, modifiers: .primaryEditing)))
    }
    #expect(host.environment.clipboard.read().html == "<b>café</b>")
    #expect(host.clipboard.read().plainText == "café")
    #expect(field.edit.text.isEmpty)
  }

  #if os(macOS)
    @Test("Isolated NSPasteboard preserves binary images, RTF, URIs and change metadata")
    @MainActor
    func namedPasteboard() throws {
      let driver = MacClipboardDriver(name: "serena.spike.\(UInt64.random(in: 0...UInt64.max))")
      defer { driver.releaseNamedBoard() }
      var payload = ClipboardPayload.plainText("Serena", isConcealed: true)
      payload.set([137, 80, 78, 71, 13, 10, 26, 10], for: .png)
      payload.set([255, 216, 255, 217], for: .jpeg)
      payload.setString("GIF89a", for: .gif)
      payload.setString("{\\rtf1 Serena}", for: .rtf)
      payload.setString("file:///tmp/first\r\nfile:///tmp/second", for: .uriList)
      let revision = try #require(driver.write(payload))
      #expect(driver.snapshot(after: revision, includeData: false) == nil)
      let metadata = try #require(driver.snapshot(after: nil, includeData: false))
      #expect(metadata.payload.pngBytes == nil)
      #expect(metadata.types.contains(.gif))
      #expect(metadata.payload.plainText == "Serena")
      let fresh = try #require(driver.snapshot(after: revision, includeData: true))
      #expect(fresh.payload == payload)
      let next = try #require(driver.write(.init()))
      #expect(next != revision)
      #expect(driver.snapshot(after: revision, includeData: false)?.types == [])
    }

    @Test("Late promise completions cannot deliver into a replacement drag or closed window")
    func promiseAttempts() {
      var state = PromisedDropMachine.State.idle
      var sequence = AttemptSequence()
      func send(_ event: PromisedDropMachine.Event) -> Effects<PromisedDropMachine.Effect> {
        PromisedDropMachine.step(state: &state, sequence: &sequence, event: event)
      }
      _ = send(.receive(count: 1, drop: .init()))
      let stale = sequence.current
      _ = send(.receive(count: 2, drop: .init()))
      let current = sequence.current
      #expect(send(.copied(stale, "/stale.mov")).isEmpty)
      #expect(send(.copied(current, "/first.png")).isEmpty)
      guard case .one(.deliver(let token, let drop)) = send(.copied(current, "/second.mp4"))
      else {
        Issue.record("Missing promised drop")
        return
      }
      #expect(token == current)
      #expect(drop.paths == ["/first.png", "/second.mp4"])
      _ = send(.close)
      #expect(send(.copied(current, "/after-close.png")).isEmpty)
      #expect(send(.receive(count: 1, drop: .init())).isEmpty)
    }
  #endif
}

extension InputClipboardDropSpikeTests {
  enum Revocation: Sendable, CaseIterable {
    case removed, disabled, covered
  }

  @Test("Revoking a pressed drag source disarms it across commits", arguments: Revocation.allCases)
  @AppActor
  func revokeSource(_ revocation: Revocation) async throws {
    func content(_ state: Revocation?) -> some View {
      VStack {
        if state != .removed {
          Text("Source").id("source").osDraggable(.text("offer")).disabled(state == .disabled)
        }
        if state == .covered {
          Text("Modal").modal()
        }
      }
    }
    let session = try await HeadlessSession { content(nil) }
    let host = session.host
    let recorder = DragRecorder()
    host.nativeDropBridge = recorder
    let frame = try #require(host.layoutRect(forKey: "source"))
    let start = SIMD2(frame.x + 2, frame.y + 2)
    try await host.dispatch(.pointer(.init(position: start, phase: .down)))
    host.root = content(revocation)
    try await session.settle()
    try await host.dispatch(.pointer(.init(position: start + [12, 0], phase: .moved)))
    #expect(recorder.offers.withLock { $0.isEmpty })
    host.root = content(nil)
    try await session.settle()
    try await host.dispatch(.pointer(.init(position: start + [20, 0], phase: .moved)))
    #expect(recorder.offers.withLock { $0.isEmpty })
    try await host.dispatch(.pointer(.init(position: start, phase: .up)))
    try await host.dispatch(.pointer(.init(position: start, phase: .down)))
    try await host.dispatch(.pointer(.init(position: start + [10, 0], phase: .moved)))
    #expect(recorder.offers.withLock { $0 } == [.text("offer")])
  }

  #if os(macOS)
    @Test("A movie's preview does not divert hover or delivery into a nested image zone")
    @AppActor
    func movieWithPreview() async throws {
      var image = false
      var video = false
      var receipts: [FileDropKind] = []
      let session = try await HeadlessSession {
        VStack {
          Text("Inside").id("image")
            .onFileDrop(of: [.image], isTargeted: Binding(get: { image }, set: { image = $0 })) {
              _ in receipts.append(.image)
            }
        }.onFileDrop(of: [.video], isTargeted: Binding(get: { video }, set: { video = $0 })) {
          _ in receipts.append(.video)
        }
      }
      let host = session.host
      let rect = try #require(host.layoutRect(forKey: "image"))
      let point = SIMD2(rect.x + 2, rect.y + 2)
      var textFile = ClipboardPayload()
      textFile.setString("file:///tmp/readme.txt", for: .uriList)
      let text = MacDropBridge.Offer(.init(payload: textFile), promisedTypes: [], at: point)
      #expect(text.kinds == text.drop.kinds)
      try await host.dispatch(.fileDragHover(.init(position: point, kinds: text.kinds)))
      #expect(!image && !video)
      let png = ClipboardSnapshot(payload: .init(representations: [.png: [7, 8]]))
      let raw = MacDropBridge.Offer(png, promisedTypes: [], at: point)
      try await host.dispatch(.fileDragHover(.init(position: point, kinds: raw.kinds)))
      #expect(image && !video)
      try await host.dispatch(.fileDrop(raw.drop))
      let offer = MacDropBridge.Offer(png, promisedTypes: ["com.apple.quicktime-movie"], at: point)
      #expect(offer.receivePromises)
      #expect(offer.kinds == [.file, .video])
      try await host.dispatch(.fileDragHover(.init(position: point, kinds: offer.kinds)))
      #expect(!image && video)
      var delivered = offer.drop
      delivered.paths = ["/tmp/movie.mov"]
      #expect(delivered.kinds == offer.kinds)
      try await host.dispatch(.fileDrop(delivered))
      #expect(receipts == [.image, .video])
      #expect(!image && !video)
    }
  #endif
}
