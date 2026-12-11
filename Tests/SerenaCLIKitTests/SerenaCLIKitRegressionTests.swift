import Observation
import SerenaAppTooling
import SerenaCLIKit
import SerenaCore
import SerenaHost
import SerenaInspector
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Subprocess
import Testing

#if canImport(System)
  import System
#else
  import SystemPackage
#endif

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
private final class RegressionDemoModel {
  var pressCount: Int = 0
  var note: String = ""
}

private struct RegressionDemoView: View {
  let model: RegressionDemoModel

  var body: some View {
    let theme = Environment(\.theme).wrappedValue
    VStack(alignment: .leading, spacing: theme.spacing.md) {
      Button("Submit (\(model.pressCount))") {
        model.pressCount += 1
      }
      .id("submit-btn")
      TextField("Note", text: Binding(get: { model.note }, set: { model.note = $0 }))
        .id("note-input")
    }
    .padding(theme.spacing.md)
    .background(theme.palette.surface)
    .id("regression-root")
  }
}

private func regressionTempPath(_ label: String, ext: String) -> String {
  let pid: Int32
  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    pid = Int32(getpid())
  #else
    pid = 0
  #endif
  let suffix = UInt32.random(in: 100_000...999_999)
  let base = POSIXFileIO.temporaryDirectory
  let sep = base.hasSuffix("/") || base.hasSuffix("\\") ? "" : "/"
  return "\(base)\(sep)serena-reg-\(label)-\(pid)-\(suffix).\(ext)"
}

@Suite("SerenaCLIKit Review Blocker Regressions")
struct SerenaCLIKitRegressionTests {
  @Test("Blocker 1: --inspector-sock + --hot-tokens shuts down cleanly and survives bad JSON")
  func inspectorWithHotTokensGracefulShutdownAndBadJSON() async throws {
    let sockPath = regressionTempPath("insp", ext: "sock")
    let tokenPath = regressionTempPath("tokens", ext: "json")
    defer {
      POSIXFileIO.removeIfExists(at: sockPath)
      POSIXFileIO.removeIfExists(at: tokenPath)
    }

    try POSIXFileIO.writeUTF8("{\"background\":\"#111827\",\"radiusMedium\":12}", to: tokenPath)

    let result = try await SerenaAppRunner.run(
      sceneName: "hot-inspector",
      arguments: [
        "--size", "280x180",
        "--inspector-sock", sockPath,
        "--hot-tokens", tokenPath,
      ],
      dropExecutableName: false,
      onInspectorReady: { _, _ in
        let client = try await InspectorClient.connect(to: .unixDomainSocket(path: sockPath))
        do {
          let ping = try await client.call(method: "inspector.ping")
          #expect(ping["version"] == .string("1.0"))

          // Write malformed JSON and wait across multiple poll ticks; watcher must not crash.
          try POSIXFileIO.writeUTF8("{not valid json", to: tokenPath)
          try await Task.sleep(for: .milliseconds(70))

          // Recover with valid updated JSON and confirm inspector remains responsive.
          try POSIXFileIO.writeUTF8(
            "{\"background\":\"#222831\",\"radiusMedium\":18}", to: tokenPath)
          try await Task.sleep(for: .milliseconds(60))

          let pingAfter = try await client.call(method: "inspector.ping")
          #expect(pingAfter["version"] == .string("1.0"))
          await client.close()
        } catch {
          await client.close()
          throw error
        }
      },
      makeRoot: { RegressionDemoView(model: RegressionDemoModel()) }
    )

    #expect(result.exitCode == 0)
    #expect(result.appliedHotTokens)
    #expect(!POSIXFileIO.fileExists(at: sockPath))
  }

  @Test(
    "Blocker 2 & 3: VideoRecorder blocks NUL/protocol/flag injection, checks X_OK, reports EPIPE")
  func videoRecorderHardeningAndErrorReporting() async throws {
    let args = VideoRecorder.buildFFmpegArguments(
      width: 64,
      height: 48,
      fps: 30.0,
      outputPath: "-v"
    )
    #expect(args.contains("-protocol_whitelist"))
    #expect(args.contains("file,pipe"))
    #expect(args.last == "file:-v")

    let httpArgs = VideoRecorder.buildFFmpegArguments(
      width: 64,
      height: 48,
      fps: 30.0,
      outputPath: "http://example.com/evil.mp4"
    )
    #expect(httpArgs.last == "file:http://example.com/evil.mp4")

    let frame = RGBA8Framebuffer(width: 64, height: 48, clear: .white)
    let recorder = VideoRecorder()
    do {
      try await recorder.encode(frames: [frame], fps: 30.0, outputPath: "/tmp/bad\0path.mp4")
      Issue.record("Expected invalidOutputPath for embedded NUL byte")
    } catch {
      #expect(error == .invalidOutputPath("/tmp/bad\0path.mp4"))
    }

    let nonexistentPathRecorder = VideoRecorder(executablePath: "/tmp/serena-no-such-ffmpeg")
    #expect(!(await nonexistentPathRecorder.isFFmpegAvailable()))

    let nonExecPath = regressionTempPath("nonexec", ext: "txt")
    defer { POSIXFileIO.removeIfExists(at: nonExecPath) }
    try POSIXFileIO.writeUTF8("not executable", to: nonExecPath)
    let nonExecRecorder = VideoRecorder(executablePath: nonExecPath)
    #expect(!(await nonExecRecorder.isFFmpegAvailable()))

    if await recorder.isFFmpegAvailable() {
      let manyFrames = [RGBA8Framebuffer](repeating: frame, count: 16)
      do {
        try await recorder.encode(
          frames: manyFrames,
          fps: 30.0,
          outputPath: "/nonexistent-serena-dir-99999/out.mp4"
        )
        Issue.record("Expected encodingFailed for unwritable output directory")
      } catch {
        guard case .encodingFailed(let status, _) = error else {
          Issue.record("Expected .encodingFailed, got \(error)")
          return
        }
        #expect(!status.isEmpty)
      }
    }
  }

  @Test("Blocker 4: POSIXFileIO rejects empty and embedded NUL paths without truncating")
  func posixFileIORejectsEmbeddedNulPaths() throws {
    let realPath = regressionTempPath("real", ext: "txt")
    defer { POSIXFileIO.removeIfExists(at: realPath) }
    try POSIXFileIO.writeUTF8("original", to: realPath)

    let nulPath = "\(realPath)\0.ignored"
    #expect(!POSIXFileIO.fileExists(at: nulPath))
    #expect(!POSIXFileIO.fileExists(at: ""))
    #expect(POSIXFileIO.fileStat(at: nulPath) == nil)
    #expect(POSIXFileIO.modificationTime(at: nulPath) == nil)
    #expect(!POSIXFileIO.removeIfExists(at: nulPath))
    #expect(POSIXFileIO.fileExists(at: realPath))

    #expect(throws: FileIOError.invalidPath(path: nulPath)) {
      _ = try POSIXFileIO.readBytes(at: nulPath)
    }
    #expect(throws: FileIOError.invalidPath(path: nulPath)) {
      try POSIXFileIO.writeUTF8("overwrite", to: nulPath)
    }
    #expect(try POSIXFileIO.readUTF8(at: realPath) == "original")
  }

  @Test("Blocker 5: ContactStripComposer guards separatorWidth and outer border overflow")
  func contactStripOverflowProtection() {
    let frame = RGBA8Framebuffer(width: 8, height: 8, clear: .white)
    do {
      _ = try ContactStripComposer.compose(
        [frame],
        columns: 1,
        separatorWidth: Int.max,
        includeOuterBorder: false
      )
      Issue.record("Expected dimensionsTooLarge for Int.max separatorWidth")
    } catch {
      guard case .dimensionsTooLarge = error else {
        Issue.record("Unexpected error: \(error)")
        return
      }
    }

    do {
      _ = try ContactStripComposer.compose(
        [frame, frame],
        columns: 2,
        separatorWidth: Int.max / 2,
        includeOuterBorder: true
      )
      Issue.record("Expected dimensionsTooLarge for huge outer border")
    } catch {
      guard case .dimensionsTooLarge = error else {
        Issue.record("Unexpected error: \(error)")
        return
      }
    }
  }
}

extension SerenaCLIKitRegressionTests {
  @Test("Blocker 6: TokenPatch rejects Float overflow, out-of-range colors, and non-object groups")
  func tokenPatchStrictValidation() {
    let invalidPayloads = [
      "{\"radiusMedium\": 1e308}",
      "{\"paddingMedium\": 20000}",
      "{\"accent\": [1.5, 0.0, 0.0]}",
      "{\"accent\": [-0.1, 0.0, 0.0]}",
      "{\"accent\": [0.1, 0.2, 0.3, 1.5]}",
      "{\"accent\": [0.1, 0.2, 0.3, \"bad\"]}",
      "{\"accent\": {\"r\": 0.2, \"g\": 0.3, \"b\": 0.4, \"a\": \"bad\"}}",
      "{\"accent\": {\"r\": 0.2, \"g\": 0.3, \"b\": 0.4, \"alpha\": -0.5}}",
      "{\"palette\": 42}",
      "{\"radii\": \"bad\"}",
      "{\"spacing\": []}",
      "{\"padding\": true}",
    ]
    for payload in invalidPayloads {
      do {
        _ = try TokenPatch.parse(payload)
        Issue.record("Expected TokenPatchError.invalidTokenValue for \(payload)")
      } catch {
        guard case .invalidTokenValue = error else {
          Issue.record("Expected invalidTokenValue for \(payload), got \(error)")
          continue
        }
      }
    }
  }

  @Test("Blocker 7: Upper-bounded timestamps, Float overflow checks, typed script fields, & CRLF")
  @AppActor
  func timestampBoundsFloatChecksAndCRLF() async throws {
    #expect(throws: CLIArgsError.invalidNumber(flag: "--at", value: "1e20")) {
      _ = try CLIArgs.parse(["--at", "1e20"])
    }
    #expect(throws: ScriptReplayError.invalidTimestamp(index: 0)) {
      _ = try ScriptReplay.parse("[{\"at\": 1e20, \"action\": \"press\", \"id\": \"a\"}]")
    }

    let badFieldScripts = [
      "[{\"at\": 0.1, \"action\": \"click\", \"x\": 1e308, \"y\": 10}]",
      "[{\"at\": 0.1, \"action\": \"click\", \"x\": \"bad\", \"y\": 10}]",
      "[{\"at\": 0.1, \"action\": \"press\", \"id\": 123}]",
      "[{\"at\": 0.1, \"action\": \"type\", \"text\": 99}]",
      "[{\"at\": 0.1, \"action\": \"click\", \"x\": 1, \"y\": 1, \"clickCount\": \"two\"}]",
      "[{\"at\": 0.1, \"action\": \"click\", \"x\": 1, \"y\": 1, \"button\": 5}]",
    ]
    for script in badFieldScripts {
      do {
        _ = try ScriptReplay.parse(script)
        Issue.record("Expected invalidField for \(script)")
      } catch {
        guard case .invalidField = error else {
          Issue.record("Expected invalidField for \(script), got \(error)")
          continue
        }
      }
    }

    let model = RegressionDemoModel()
    let session = try await HeadlessSession(size: (240, 160)) {
      RegressionDemoView(model: model)
    }
    #expect(try await session.focus(id: "submit-btn"))
    try await session.type("\r\n")
    #expect(model.pressCount == 1)
  }

  @Test("Blocker 8: Traced ScriptReplay with move & resize never produces zero-dt hitches")
  func tracedMoveAndResizeHasNoHitch() async throws {
    let scriptPath = regressionTempPath("move-resize", ext: "json")
    let tracePath = regressionTempPath("move-resize", ext: "jsonl")
    defer {
      POSIXFileIO.removeIfExists(at: scriptPath)
      POSIXFileIO.removeIfExists(at: tracePath)
    }

    let script = """
      [
        {"at": 0.05, "action": "move", "x": 20, "y": 20},
        {"at": 0.05, "action": "resize", "width": 320, "height": 220},
        {"at": 0.10, "action": "move", "x": 40, "y": 30}
      ]
      """
    try POSIXFileIO.writeUTF8(script, to: scriptPath)

    let runResult = try await SerenaAppRunner.run(
      sceneName: "trace-check",
      arguments: [
        "--size", "280x180",
        "--fps", "60",
        "--script", scriptPath,
        "--at", "0.15",
        "--trace", tracePath,
      ],
      dropExecutableName: false,
      makeRoot: { RegressionDemoView(model: RegressionDemoModel()) }
    )

    #expect(runResult.exitCode == 0)
    #expect(runResult.traceFrameCount > 0)
    #expect(runResult.traceHasHitch == false)
  }

  @Test("Blocker 9: DynamicViewReloader rejects empty/NUL paths & symbols and deduplicates probe")
  func dynamicViewReloaderHardening() throws {
    let emptyProbe = DynamicViewReloader.probe(path: "")
    #expect(!emptyProbe.isLoaded)
    #expect(emptyProbe.errorMessage != nil)

    let nulProbe = DynamicViewReloader.probe(path: "/usr/lib/libSystem.B.dylib\0junk")
    #expect(!nulProbe.isLoaded)

    let reloader = DynamicViewReloader()
    do {
      _ = try reloader.load(path: "")
      Issue.record("Expected openFailed for empty path")
    } catch {
      guard case .openFailed = error else {
        Issue.record("Unexpected error: \(error)")
        return
      }
    }

    #if !os(Windows)
      try reloader.loadCurrentProcess()
      #expect(!reloader.hasSymbol(""))
      #expect(!reloader.hasSymbol("getpid\0junk"))
      #expect(reloader.hasSymbol("getpid"))
      reloader.unload()
    #endif

    #if os(macOS)
      let sysLib = "/usr/lib/libSystem.B.dylib"
      let probe = DynamicViewReloader.probe(
        path: sysLib,
        revisionSymbol: "serena_absent_revision",
        requiredSymbols: ["getpid", "getpid"]
      )
      #expect(probe.isLoaded)
      #expect(probe.resolvedSymbols == ["getpid"])
    #endif
  }

  #if !os(Windows)
    @Test("Blocker 9: DynamicViewReloader genuinely reloads rebuilt shared library at same path")
    func dynamicViewReloaderSamePathHotReload() async throws {
      let compiler: Executable = .name("cc")
      guard let compilerPath = try? await compiler.resolveExecutablePath(in: .inherit),
        POSIXFileIO.isExecutableFile(at: compilerPath.string)
      else {
        return
      }

      let cPath = regressionTempPath("hotlib", ext: "c")
      #if os(macOS)
        let libPath = regressionTempPath("hotlib", ext: "dylib")
        let sharedFlags = ["-dynamiclib", "-o", libPath, cPath]
      #else
        let libPath = regressionTempPath("hotlib", ext: "so")
        let sharedFlags = ["-shared", "-fPIC", "-o", libPath, cPath]
      #endif
      defer {
        POSIXFileIO.removeIfExists(at: cPath)
        POSIXFileIO.removeIfExists(at: libPath)
      }

      let rev1Source =
        "#include <stdint.h>\nint64_t serena_hot_reload_revision(void) { return 1; }\n"
      try POSIXFileIO.writeUTF8(rev1Source, to: cPath)
      let build1 = try await Subprocess.run(
        .path(compilerPath),
        arguments: Arguments(sharedFlags),
        output: .discarded,
        error: .string(limit: 16_384)
      )
      #expect(build1.terminationStatus.isSuccess)

      let reloader = DynamicViewReloader()
      defer { reloader.unload() }
      let initial = try reloader.load(path: libPath)
      #expect(initial.isLoaded)
      #expect(initial.revision == 1)
      #expect(try reloader.queryRevision() == 1)
      #expect(try reloader.reloadIfChanged() == nil)

      // Rebuild at the EXACT same path with revision 2 (padding comment ensures distinct size/mtime).
      let rev2Source =
        "#include <stdint.h>\n/* rev2 */\nint64_t serena_hot_reload_revision(void) { return 2; }\n"
      try POSIXFileIO.writeUTF8(rev2Source, to: cPath)
      try await Task.sleep(for: .milliseconds(20))
      let build2 = try await Subprocess.run(
        .path(compilerPath),
        arguments: Arguments(sharedFlags),
        output: .discarded,
        error: .string(limit: 16_384)
      )
      #expect(build2.terminationStatus.isSuccess)

      let reloaded = try #require(try reloader.reloadIfChanged())
      #expect(reloaded.isLoaded)
      #expect(reloaded.revision == 2)
      #expect(try reloader.queryRevision() == 2)
      #expect(reloader.loadCount == 2)
    }
  #endif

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
