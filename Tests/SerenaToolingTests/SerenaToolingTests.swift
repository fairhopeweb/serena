import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaInspector
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaTooling
import SerenaUI
import Testing

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#endif

@AppActor
@Observable
private final class ToolingDemoModel {
  var isOn: Bool = false
  var pressCount: Int = 0
  var note: String = ""
  var lastScrollY: Float = 0.0
}

private struct ToolingDemoView: View {
  let model: ToolingDemoModel
  @Environment(\.theme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: theme.spacing.md) {
      Text(model.isOn ? "Power On (\(model.pressCount))" : "Power Off (\(model.pressCount))")
        .font(theme.typography.headline)
        .id("status-label")
      Toggle("Power Switch", isOn: Binding(get: { model.isOn }, set: { model.isOn = $0 }))
        .id("power-switch")
      Button("Increment") {
        model.pressCount += 1
      }
      .id("inc-button")
      TextField(
        "Note",
        text: Binding(get: { model.note }, set: { model.note = $0 }),
        prompt: Text("Enter note")
      )
      .id("note-field")
    }
    .padding(theme.spacing.lg)
    .background(theme.palette.surface)
    .cornerRadius(theme.radii.md)
    .id("demo-root")
  }
}

private struct SecondarySceneView: View {
  @Environment(\.theme) private var theme

  var body: some View {
    VStack(spacing: theme.spacing.sm) {
      Text("Secondary Scene")
        .font(theme.typography.title)
        .id("secondary-title")
    }
    .padding(theme.spacing.md)
    .background(theme.palette.surface)
    .id("secondary-root")
  }
}

private enum ToolingTestPaths {
  static func uniquePath(prefix: String, ext: String) -> String {
    let pid: Int32
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      pid = Int32(getpid())
    #else
      pid = 0
    #endif
    let suffix = UInt32.random(in: 100_000...999_999)
    let base = POSIXFileIO.temporaryDirectory
    let sep = base.hasSuffix("/") || base.hasSuffix("\\") ? "" : "/"
    return "\(base)\(sep)serena-tool-\(prefix)-\(pid)-\(suffix).\(ext)"
  }

  static func findNode(in tree: JSONValue, key targetKey: String) -> JSONValue? {
    if let rootNode = tree["tree"] {
      return Self.findNode(in: rootNode, key: targetKey)
    }
    if tree["key"]?.stringValue == targetKey {
      return tree
    }
    if let children = tree["children"]?.arrayValue {
      for child in children {
        if let found = Self.findNode(in: child, key: targetKey) {
          return found
        }
      }
    }
    return nil
  }

  static func containsASCII(_ bytes: [UInt8], marker: String) -> Bool {
    let needle = Array(marker.utf8)
    guard !needle.isEmpty && bytes.count >= needle.count else { return false }
    for start in 0...(bytes.count - needle.count) {
      var matched = true
      for offset in 0..<needle.count where bytes[start + offset] != needle[offset] {
        matched = false
        break
      }
      if matched { return true }
    }
    return false
  }
}

@Suite("SerenaTooling Headless Harness, CLI, Runner, Video & Hot Reload")
struct SerenaToolingTests {
  @Test("HeadlessSession drives interactive UI, verifies PNG, tree, pick, layout, trace & strip")
  @AppActor
  func headlessSessionEndToEnd() async throws {
    let model = ToolingDemoModel()
    let session = try await HeadlessSession(size: (360, 260), scale: 1.0) {
      ToolingDemoView(model: model)
    }

    let initialPNG = try await session.snapPNG()
    let initialMeta = try PNGCodec.validate(initialPNG)
    #expect(initialMeta.width == 360)
    #expect(initialMeta.height == 260)

    #expect(try await session.press(id: "power-switch"))
    #expect(model.isOn)
    let retargetTrace = try await session.recordTrace(for: .milliseconds(250), fps: 120.0)
    #expect(!retargetTrace.hasHitch)
    #expect(retargetTrace.frameCount >= 30)
    #expect(retargetTrace.maxVelocityJump.isFinite)
    let jsonlLines = retargetTrace.jsonl.split(separator: "\n")
    #expect(jsonlLines.count == retargetTrace.frameCount + 1)
    let header = try JSONValue.parse(String(jsonlLines[0]))
    #expect(header["type"] == .string("header"))

    #expect(try await session.press(id: "inc-button"))
    #expect(model.pressCount == 1)

    #expect(try await session.focus(id: "note-field"))
    try await session.type("serena!")
    try await session.key(.backspace)
    #expect(model.note == "serena")

    let settledFrames = try await session.settle(maxFrames: 240, fps: 120.0)
    #expect(settledFrames >= 1)

    let afterPNG = try await session.snapPNG()
    _ = try PNGCodec.validate(afterPNG)
    #expect(afterPNG != initialPNG)

    let treeText = try await session.treeJSON()
    let treeJSON = try JSONValue.parse(treeText)
    let buttonNode = try #require(ToolingTestPaths.findNode(in: treeJSON, key: "inc-button"))
    let provenance = try #require(buttonNode["provenance"]?.stringValue)
    #expect(provenance.contains("SerenaToolingTests.swift:"))

    let layout = try #require(try await session.explainLayout(key: "inc-button"))
    #expect(layout.finalRect.width > 0)
    #expect(layout.finalRect.height > 0)

    let center = SIMD2<Float>(
      layout.finalRect.x + layout.finalRect.width * 0.5,
      layout.finalRect.y + layout.finalRect.height * 0.5
    )
    let picked = try await session.pick(at: center)
    #expect(picked.hits.contains(where: { $0.key == "inc-button" }))

    try await session.click(at: center)
    #expect(model.pressCount == 2)

    try await session.scroll(at: center, delta: SIMD2(0, -24))
    _ = try await session.advance(by: .milliseconds(50), fps: 60.0)

    let stripPNG = try await session.captureStrip(frames: 4, fps: 30.0, columns: 2)
    let stripMeta = try PNGCodec.validate(stripPNG)
    #expect(stripMeta.width == 360 * 2 + 1)
    #expect(stripMeta.height == 260 * 2 + 1)
  }

  @Test("CLIArgs parses every supported flag, inline syntax, help text, and validation errors")
  func cliArgsParsingAndValidation() throws {
    let parsed = try CLIArgs.parse([
      "--snap", "/tmp/a.png",
      "--tree=/tmp/a.json",
      "--script", "/tmp/events.json",
      "--trace", "/tmp/a.jsonl",
      "--strip", "/tmp/strip.png",
      "--video=/tmp/out.mp4",
      "--at", "0.35",
      "--size", "640x480",
      "--scale", "2",
      "--theme", "dark",
      "--fps", "120",
      "--frames", "12",
      "--cols", "3",
      "--settle",
      "--scene", "demo",
      "--list-scenes",
      "--inspector-sock", "/tmp/serena.sock",
      "--hot-tokens", "/tmp/tokens.json",
    ])

    #expect(parsed.snapPath == "/tmp/a.png")
    #expect(parsed.treePath == "/tmp/a.json")
    #expect(parsed.scriptPath == "/tmp/events.json")
    #expect(parsed.tracePath == "/tmp/a.jsonl")
    #expect(parsed.stripPath == "/tmp/strip.png")
    #expect(parsed.videoPath == "/tmp/out.mp4")
    #expect(parsed.atSeconds == 0.35)
    #expect(parsed.width == 640)
    #expect(parsed.height == 480)
    #expect(parsed.scale == 2.0)
    #expect(parsed.colorScheme == .dark)
    #expect(parsed.fps == 120.0)
    #expect(parsed.frames == 12)
    #expect(parsed.columns == 3)
    #expect(parsed.settle)
    #expect(parsed.scene == "demo")
    #expect(parsed.listScenes)
    #expect(parsed.inspectorSocketPath == "/tmp/serena.sock")
    #expect(parsed.hotTokensPath == "/tmp/tokens.json")
    #expect(parsed.hasHeadlessOutputs)

    let help = CLIArgs.helpText(executableName: "demo-app")
    #expect(help.contains("Usage: demo-app"))
    #expect(help.contains("--snap <out.png>"))
    #expect(help.contains("--inspector-sock <path>"))
    #expect(help.contains("--hot-tokens <path>"))
    #expect(help.contains("--log-level <level>"))

    #expect(throws: CLIArgsError.unknownFlag("--bogus")) {
      _ = try CLIArgs.parse(["--bogus"])
    }
    #expect(throws: CLIArgsError.missingValue(flag: "--snap")) {
      _ = try CLIArgs.parse(["--snap"])
    }
    #expect(throws: CLIArgsError.invalidSize("800by600")) {
      _ = try CLIArgs.parse(["--size", "800by600"])
    }
    #expect(throws: CLIArgsError.invalidTheme("neon")) {
      _ = try CLIArgs.parse(["--theme", "neon"])
    }
    #expect(throws: CLIArgsError.invalidNumber(flag: "--fps", value: "0")) {
      _ = try CLIArgs.parse(["--fps", "0"])
    }
    #expect(throws: CLIArgsError.unexpectedPositionalArgument("extra")) {
      _ = try CLIArgs.parse(["extra"])
    }
  }

  @Test("ScriptReplay parses synthetic input JSON, sorts timestamps stably, and rejects bad input")
  func scriptReplayParsing() throws {
    let rawJSON = """
      [
        {"at": 0.5, "action": "scroll", "x": 100, "y": 100, "dy": -40},
        {"at": 0.1, "action": "click", "x": 50, "y": 50},
        {"at": 0.2, "action": "press", "id": "switch"},
        {"at": 0.3, "action": "type", "text": "hi"},
        {"at": 0.4, "action": "key", "code": "enter", "modifiers": ["shift"]}
      ]
      """
    let events = try ScriptReplay.parse(rawJSON)
    #expect(events.count == 5)
    #expect(events[0] == ScriptEvent(at: 0.1, action: .click(x: 50, y: 50)))
    #expect(events[1] == ScriptEvent(at: 0.2, action: .press(id: "switch")))
    #expect(events[2] == ScriptEvent(at: 0.3, action: .type(text: "hi")))
    #expect(events[3] == ScriptEvent(at: 0.4, action: .key(code: .enter, modifiers: [.shift])))
    #expect(events[4] == ScriptEvent(at: 0.5, action: .scroll(x: 100, y: 100, dx: 0, dy: -40)))

    #expect(throws: ScriptReplayError.invalidRootFormat) {
      _ = try ScriptReplay.parse("{\"other\": []}")
    }
    #expect(throws: ScriptReplayError.invalidTimestamp(index: 0)) {
      _ = try ScriptReplay.parse("[{\"at\": -1, \"action\": \"press\", \"id\": \"x\"}]")
    }
    #expect(throws: ScriptReplayError.invalidAction(index: 0, action: "teleport")) {
      _ = try ScriptReplay.parse("[{\"at\": 0.1, \"action\": \"teleport\"}]")
    }
  }

  @Test("SerenaAppRunner lists scenes and writes snap, tree, trace, and strip artifacts")
  func appRunnerEndToEndArtifacts() async throws {
    let scriptPath = ToolingTestPaths.uniquePath(prefix: "script", ext: "json")
    let tokensPath = ToolingTestPaths.uniquePath(prefix: "tokens", ext: "json")
    let snapPath = ToolingTestPaths.uniquePath(prefix: "snap", ext: "png")
    let treePath = ToolingTestPaths.uniquePath(prefix: "tree", ext: "json")
    let tracePath = ToolingTestPaths.uniquePath(prefix: "trace", ext: "jsonl")
    let stripPath = ToolingTestPaths.uniquePath(prefix: "strip", ext: "png")
    defer {
      for path in [scriptPath, tokensPath, snapPath, treePath, tracePath, stripPath] {
        POSIXFileIO.removeIfExists(at: path)
      }
    }

    let scriptJSON = """
      [
        {"at": 0.05, "action": "press", "id": "power-switch"},
        {"at": 0.10, "action": "press", "id": "inc-button"},
        {"at": 0.15, "action": "focus", "id": "note-field"},
        {"at": 0.15, "action": "type", "text": "ok"}
      ]
      """
    let tokenJSON = """
      {"background":"#111827","surface":"#1f2937","accent":"#10b981","radiusMedium":14}
      """
    try POSIXFileIO.writeUTF8(scriptJSON, to: scriptPath)
    try POSIXFileIO.writeUTF8(tokenJSON, to: tokensPath)

    let scenes: [AppSceneEntry<ToolingDemoView>] = [
      AppSceneEntry(name: "primary", description: "Interactive controls") {
        ToolingDemoView(model: ToolingDemoModel())
      },
      AppSceneEntry(name: "alt", description: "Alternate preset") {
        ToolingDemoView(model: ToolingDemoModel())
      },
    ]

    let listResult = try await SerenaAppRunner.run(
      scenes: scenes,
      arguments: ["--list-scenes"],
      dropExecutableName: false
    )
    let listed = try JSONValue.parse(listResult.standardOutput)
    #expect(listed.arrayValue?.count == 2)

    let runResult = try await SerenaAppRunner.run(
      scenes: scenes,
      arguments: [
        "--scene", "primary", "--size", "320x240", "--scale", "1", "--fps", "60",
        "--frames", "4", "--cols", "2", "--script", scriptPath, "--at", "0.25", "--settle",
        "--hot-tokens", tokensPath, "--snap", snapPath, "--tree", treePath,
        "--trace", tracePath, "--strip", stripPath,
      ],
      dropExecutableName: false
    )

    #expect(runResult.exitCode == 0)
    #expect(runResult.sceneName == "primary")
    #expect(runResult.appliedHotTokens)
    #expect(runResult.traceFrameCount > 0)
    #expect(runResult.traceHasHitch == false)
    #expect(runResult.writtenFiles == [snapPath, treePath, tracePath, stripPath])

    let snapMeta = try PNGCodec.validate(try POSIXFileIO.readBytes(at: snapPath))
    #expect(snapMeta.width == 320 && snapMeta.height == 240)

    let treeJSON = try JSONValue.parse(try POSIXFileIO.readUTF8(at: treePath))
    let noteNode = try #require(ToolingTestPaths.findNode(in: treeJSON, key: "note-field"))
    #expect(noteNode["value"] == .string("ok"))
    #expect(noteNode["provenance"]?.stringValue?.contains("SerenaToolingTests.swift:") == true)

    let traceLines = try POSIXFileIO.readUTF8(at: tracePath).split(separator: "\n")
    #expect(traceLines.count >= 2)
    #expect(try JSONValue.parse(String(traceLines[0]))["launch"] == .string("primary"))

    let stripMeta = try PNGCodec.validate(try POSIXFileIO.readBytes(at: stripPath))
    #expect(stripMeta.width == 320 * 2 + 1 && stripMeta.height == 240 * 2 + 1)
  }
}

extension SerenaToolingTests {
  @Test("SerenaAppRunner serves InspectorServer inside ServiceGroup via --inspector-sock")
  func appRunnerLiveInspectorSocket() async throws {
    let sockPath = ToolingTestPaths.uniquePath(prefix: "insp", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: sockPath) }

    let result = try await SerenaAppRunner.run(
      sceneName: "inspector-demo",
      arguments: ["--size", "320x200", "--inspector-sock", sockPath],
      dropExecutableName: false,
      onInspectorReady: { _, _ in
        let client = try await InspectorClient.connect(to: .unixDomainSocket(path: sockPath))
        do {
          let ping = try await client.call(method: "inspector.ping")
          #expect(ping["version"] == .string("1.0"))
          let tree = try await client.call(method: "tree.dump")
          let title = try #require(ToolingTestPaths.findNode(in: tree, key: "secondary-title"))
          #expect(title["label"] == .string("Secondary Scene"))
          await client.close()
        } catch {
          await client.close()
          throw error
        }
      },
      makeRoot: { SecondarySceneView() }
    )
    #expect(result.exitCode == 0)
    #expect(!POSIXFileIO.fileExists(at: sockPath))
  }

  @Test("VideoRecorder encodes real MP4 via ffmpeg and reports missing ffmpeg cleanly")
  func videoRecorderFFmpegIntegrationAndErrorHandling() async throws {
    let frames: [RGBA8Framebuffer] = [
      RGBA8Framebuffer(width: 64, height: 48, clear: RGBA8Pixel(r: 220, g: 60, b: 60, a: 255)),
      RGBA8Framebuffer(width: 64, height: 48, clear: RGBA8Pixel(r: 60, g: 200, b: 80, a: 255)),
      RGBA8Framebuffer(width: 64, height: 48, clear: RGBA8Pixel(r: 60, g: 120, b: 230, a: 255)),
      RGBA8Framebuffer(width: 64, height: 48, clear: RGBA8Pixel(r: 240, g: 200, b: 40, a: 255)),
    ]

    let missingRecorder = VideoRecorder(executableName: "serena-definitely-missing-ffmpeg-bin")
    #expect(!(await missingRecorder.isFFmpegAvailable()))
    let unusedPath = ToolingTestPaths.uniquePath(prefix: "missing", ext: "mp4")
    do {
      try await missingRecorder.encode(frames: frames, fps: 24.0, outputPath: unusedPath)
      Issue.record("Expected VideoRecorderError.ffmpegNotFound")
    } catch {
      #expect(error == .ffmpegNotFound(executable: "serena-definitely-missing-ffmpeg-bin"))
    }

    let recorder = VideoRecorder()
    let available = await recorder.isFFmpegAvailable()
    if available {
      let mp4Path = ToolingTestPaths.uniquePath(prefix: "video", ext: "mp4")
      defer { POSIXFileIO.removeIfExists(at: mp4Path) }

      try await recorder.encode(frames: frames, fps: 24.0, outputPath: mp4Path)
      #expect(POSIXFileIO.fileExists(at: mp4Path))
      let mp4Bytes = try POSIXFileIO.readBytes(at: mp4Path)
      #expect(mp4Bytes.count > 64)
      #expect(ToolingTestPaths.containsASCII(mp4Bytes, marker: "ftyp"))
    } else {
      let mp4Path = ToolingTestPaths.uniquePath(prefix: "noffmpeg", ext: "mp4")
      do {
        try await recorder.encode(frames: frames, fps: 24.0, outputPath: mp4Path)
        Issue.record("Expected ffmpegNotFound when ffmpeg is absent")
      } catch {
        #expect(error == .ffmpegNotFound(executable: "ffmpeg"))
      }
    }
  }

  @Test("TokenPatchLoader detects disk updates and patches live host Theme")
  @AppActor
  func tokenPatchLoaderLiveReload() async throws {
    let tokenPath = ToolingTestPaths.uniquePath(prefix: "hot-tokens", ext: "json")
    defer { POSIXFileIO.removeIfExists(at: tokenPath) }

    try POSIXFileIO.writeUTF8(
      """
      {
        "background": "#101418",
        "surface": "#1c2228",
        "text": "#f3f4f6",
        "accent": "#22c55e",
        "radiusMedium": 16,
        "paddingMedium": 20
      }
      """,
      to: tokenPath
    )

    let session = try await HeadlessSession(size: (240, 160)) {
      SecondarySceneView()
    }
    let loader = TokenPatchLoader(path: tokenPath)
    #expect(loader.hasChanged())
    #expect(try loader.applyIfChanged(to: session.host, baseTheme: .light))
    #expect(loader.reloadCount == 1)
    #expect(loader.lastModificationTime != nil)
    #expect(session.theme.radii.md == 16.0)
    #expect(session.theme.spacing.md == 20.0)
    let expectedAccent = Color.srgb(red: 34.0 / 255.0, green: 197.0 / 255.0, blue: 94.0 / 255.0)
    #expect(session.theme.palette.accent == expectedAccent)
    #expect(!loader.hasChanged())
    #expect(try !loader.applyIfChanged(to: session.host, baseTheme: .light))

    let updatedTokens = """
      {"background":"#000000","accent":"#ff0055","radiusMedium":24,"paddingMedium":28}
      """
    try POSIXFileIO.writeUTF8(updatedTokens, to: tokenPath)
    #expect(try loader.applyIfChanged(to: session.host, baseTheme: .light))
    #expect(loader.reloadCount == 2)
    #expect(session.theme.radii.md == 24.0)
    #expect(session.theme.spacing.md == 28.0)
  }

  @Test("DynamicViewReloader safely probes missing libraries and resolves C-ABI symbols")
  func dynamicViewReloaderSafeProbe() throws {
    let missingProbe = DynamicViewReloader.probe(path: "/tmp/serena-nonexistent-hot-view.dylib")
    #expect(!missingProbe.isLoaded)
    #expect(missingProbe.errorMessage != nil)

    let reloader = DynamicViewReloader()
    #expect(!reloader.isLoaded)
    #if !os(Windows)
      do {
        _ = try reloader.load(path: "/tmp/serena-nonexistent-hot-view.dylib")
        Issue.record("Expected openFailed for missing shared library")
      } catch {
        guard case .openFailed = error else {
          Issue.record("Unexpected error: \(error)")
          return
        }
      }

      try reloader.loadCurrentProcess()
      #expect(reloader.isLoaded)
      #expect(reloader.hasSymbol("getpid"))
      let pid = try reloader.callInt32Symbol("getpid")
      #expect(pid > 0)
      reloader.unload()
      #expect(!reloader.isLoaded)
    #else
      #expect(throws: DynamicReloaderError.unsupportedPlatform) {
        _ = try reloader.load(path: "/tmp/serena-nonexistent-hot-view.dylib")
      }
      #expect(throws: DynamicReloaderError.unsupportedPlatform) {
        try reloader.loadCurrentProcess()
      }
    #endif
  }
}
