import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import Testing

@testable import SerenaUI

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

private struct BackgroundOnChangeSaveView: View {
  @Environment(\.scenePhase) private var scenePhase
  @AppStorage("bgDraft") private var draft: String = "initial"

  var body: some View {
    Text("draft:\(draft):\(scenePhase)")
      .id("bg-draft-label")
      .onChange(of: scenePhase) { _, next in
        if next == .background {
          draft = "saved-during-background-onchange"
        }
      }
  }
}

private struct DirectMutationAndControlsView: View {
  @AppStorage("directName") private var name: String = "start"
  @AppStorage("compactFlag") private var compact: Bool = false
  @AppStorage("panelWidth") private var width: Double = 200.0

  var body: some View {
    VStack {
      Button("Direct Mutate") {
        name = "mutated-directly"
      }.id("direct-mutate-btn")
      Toggle("Compact", isOn: $compact).id("compact-toggle")
      Slider(value: $width, in: 100...400, step: 50).id("width-slider")
      Text("state:\(name):\(compact):\(Int(width))").id("controls-summary")
    }
  }
}

@Suite("Phase 46 — Independent Review Blocker Regressions")
struct Phase46ReviewRegressionsTests {
  init() { ensureTestGPUBackendRegistered() }

  private static func makeTempDir(tag: String) throws -> String {
    let suffix = UInt64.random(in: 100_000...999_999)
    let base = FileManager.default.temporaryDirectory.path
    let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
    let dir = "\(trimmed)/serena-p46-reg-\(tag)-\(suffix)"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
  }

  @Test("FileAppStorageProvider follows symlinks, quarantines >8 MiB files, and avoids FIFO hangs")
  func fileProviderSymlinkOversizedAndFIFOSafety() throws {
    let dir = try Self.makeTempDir(tag: "bounded-io")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    // 1. Symlinked preferences.json loads existing keys cleanly without quarantining.
    let realPrefs = "\(dir)/real-preferences.json"
    let seed = FileAppStorageProvider(filePath: realPrefs, debounceMs: 0)
    try seed.saveRaw(Array("\"tokyo\"".utf8), forKey: "theme")
    let symPrefs = "\(dir)/symlink-preferences.json"
    try FileManager.default.createSymbolicLink(atPath: symPrefs, withDestinationPath: realPrefs)

    let symProvider = FileAppStorageProvider(filePath: symPrefs, debounceMs: 0)
    #expect(symProvider.loadRaw(forKey: "theme") == Array("\"tokyo\"".utf8))
    #expect(!FileManager.default.fileExists(atPath: "\(symPrefs).corrupt"))

    // 2. Oversized (> 8 MiB) preferences.json is rejected & quarantined, then writes recover.
    let overPath = "\(dir)/oversized.json"
    let bigData = Data(repeating: 0x20, count: FileAppStorageProvider.maxFileBytes + 128)
    try bigData.write(to: URL(fileURLWithPath: overPath))
    let overProvider = FileAppStorageProvider(filePath: overPath, debounceMs: 0)
    #expect(overProvider.allKeys.isEmpty)
    #expect(FileManager.default.fileExists(atPath: "\(overPath).corrupt"))
    try overProvider.saveRaw(Array("\"ok\"".utf8), forKey: "recovered")
    let reloaded = FileAppStorageProvider(filePath: overPath, debounceMs: 0)
    #expect(reloaded.loadRaw(forKey: "recovered") == Array("\"ok\"".utf8))

    // 3. POSIX mkfifo at preferences.json does not hang FileAppStorageProvider.init.
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      let fifoPath = "\(dir)/fifo-preferences.json"
      #expect(fifoPath.withCString { unsafe mkfifo($0, 0o600) } == 0)
      let fifoProvider = FileAppStorageProvider(filePath: fifoPath, debounceMs: 0)
      #expect(fifoProvider.allKeys.isEmpty)
    #endif
  }

  @Test("Preferences initialization leaves a nonempty directory untouched")
  func preferencesDirectoryIsNotQuarantined() throws {
    let root = try Self.makeTempDir(tag: "preferences-directory")
    defer { try? FileManager.default.removeItem(atPath: root) }
    let path = "\(root)/preferences.json"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    let child = URL(fileURLWithPath: "\(path)/important.txt")
    let contents = Data("keep me".utf8)
    try contents.write(to: child)

    let provider = FileAppStorageProvider(filePath: path)
    #expect(provider.allKeys.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: "\(path).corrupt"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: path) == ["important.txt"])
    #expect(try Data(contentsOf: child) == contents)
  }

  @Test("FileAppStorageProvider atomically replaces existing files and overwrites stale .corrupt")
  func atomicReplacementAndCorruptOverwrite() throws {
    let dir = try Self.makeTempDir(tag: "atomic-replace")
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let prefsPath = "\(dir)/preferences.json"
    let corruptPath = "\(prefsPath).corrupt"

    // Atomic replacement over an existing file leaves zero temp files and preserves latest value.
    let provider = FileAppStorageProvider(filePath: prefsPath, debounceMs: 0)
    try provider.saveRaw(Array("\"v1\"".utf8), forKey: "rev")
    try provider.saveRaw(Array("\"v2\"".utf8), forKey: "rev")
    let entries = try FileManager.default.contentsOfDirectory(atPath: dir)
    #expect(entries == ["preferences.json"])
    #expect(
      FileAppStorageProvider(filePath: prefsPath, debounceMs: 0).loadRaw(forKey: "rev")
        == Array("\"v2\"".utf8)
    )

    // Pre-existing preferences.json.corrupt is overwritten cleanly on a fresh corruption event.
    try Data("old-corrupt".utf8).write(to: URL(fileURLWithPath: corruptPath))
    try Data("{new-corrupt".utf8).write(to: URL(fileURLWithPath: prefsPath))
    let recovered = FileAppStorageProvider(filePath: prefsPath, debounceMs: 0)
    #expect(recovered.allKeys.isEmpty)
    #expect(try Data(contentsOf: URL(fileURLWithPath: corruptPath)) == Data("{new-corrupt".utf8))
    try recovered.saveRaw(Array("\"v3\"".utf8), forKey: "rev")
    #expect(
      FileAppStorageProvider(filePath: prefsPath, debounceMs: 0).loadRaw(forKey: "rev")
        == Array("\"v3\"".utf8)
    )
  }

  @Test("FileAppStorageProvider pre-validates 8 MiB encoded limit in immediate and debounced modes")
  func preValidatesEightMiBEncodedLimitWithoutPoisoning() throws {
    let dir = try Self.makeTempDir(tag: "limit-precheck")
    defer { try? FileManager.default.removeItem(atPath: dir) }

    for debounce in [0, 150] {
      let path = "\(dir)/limit-\(debounce).json"
      let provider = FileAppStorageProvider(filePath: path, debounceMs: debounce)
      try provider.saveRaw(Array("\"baseline\"".utf8), forKey: "keep")

      // 6.5 MiB raw bytes base64-encode to ~8.67 MiB (> 8 MiB limit).
      let sixPointFiveMiB = [UInt8](repeating: 0x41, count: 6_815_744)
      #expect(throws: AppStorageError.self) {
        try provider.saveRaw(sixPointFiveMiB, forKey: "huge")
      }
      #expect(provider.loadRaw(forKey: "huge") == nil)
      #expect(provider.loadRaw(forKey: "keep") == Array("\"baseline\"".utf8))

      // Multiple multi-MiB keys totaling > 8 MiB encoded fail before mutating state.
      let twoPointFiveMiB = [UInt8](repeating: 0x42, count: 2_621_440)
      try provider.saveRaw(twoPointFiveMiB, forKey: "part1")
      try provider.saveRaw(twoPointFiveMiB, forKey: "part2")
      #expect(throws: AppStorageError.self) {
        try provider.saveRaw(twoPointFiveMiB, forKey: "part3")
      }
      #expect(provider.loadRaw(forKey: "part3") == nil)

      // Subsequent valid writes flush cleanly without poisoning.
      try provider.saveRaw(Array("\"still-clean\"".utf8), forKey: "after")
      try provider.flush()
      let reloaded = FileAppStorageProvider(filePath: path, debounceMs: 0)
      #expect(reloaded.loadRaw(forKey: "keep") == Array("\"baseline\"".utf8))
      #expect(reloaded.loadRaw(forKey: "after") == Array("\"still-clean\"".utf8))
      #expect(reloaded.loadRaw(forKey: "part3") == nil)
    }
  }

  @Test("FileAppStorageProvider.removeAll clears stale disk file even when entries loaded empty")
  func removeAllClearsStaleFileWhenEntriesEmpty() throws {
    let dir = try Self.makeTempDir(tag: "remove-all-stale")
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let path = "\(dir)/preferences.json"

    // Entry with invalid base64 loads with 0 valid in-memory entries while stale JSON is on disk.
    try Data(#"{"bad":"!!!not-base64!!!"}"#.utf8).write(to: URL(fileURLWithPath: path))
    let provider = FileAppStorageProvider(filePath: path, debounceMs: 0)
    #expect(provider.allKeys.isEmpty)

    try provider.removeAll()
    let onDisk = try Data(contentsOf: URL(fileURLWithPath: path))
    #expect(String(decoding: onDisk, as: UTF8.self) == "{}")
  }

  @Test("Background .onChange(of: scenePhase) @AppStorage writes flush durably on commit")
  @AppActor
  func backgroundOnChangeAppStorageFlush() async throws {
    let dir = try Self.makeTempDir(tag: "bg-onchange")
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let path = "\(dir)/preferences.json"
    let fileProvider = FileAppStorageProvider(filePath: path, debounceMs: 5_000)

    let host = await SerenaAppHost.start(
      root: BackgroundOnChangeSaveView(),
      appStorageProvider: fileProvider
    )
    _ = await host.commit(at: 0.0)
    #expect(fileProvider.diskFlushCount == 0)

    try await host.dispatch(.scenePhaseChange(.background), at: 0.1)
    _ = await host.commit(at: 0.1)
    #expect(!fileProvider.hasPendingWrites)
    #expect(fileProvider.diskFlushCount == 1)

    // Duplicate .scenePhaseChange(.background) is a no-op with zero extra flushes.
    try await host.dispatch(.scenePhaseChange(.background), at: 0.2)
    _ = await host.commit(at: 0.2)
    #expect(fileProvider.diskFlushCount == 1)

    let reloaded = FileAppStorageProvider(filePath: path, debounceMs: 0)
    #expect(
      reloaded.loadRaw(forKey: "bgDraft")
        == Array("\"saved-during-background-onchange\"".utf8)
    )
  }

  @Test("@AppStorage supports direct wrappedValue mutation and Toggle/Slider $binding controls")
  @AppActor
  func directWrappedValueAndControlsBindings() async throws {
    let provider = MemoryAppStorageProvider()
    let host = await SerenaAppHost.start(
      root: DirectMutationAndControlsView(),
      appStorageProvider: provider
    )
    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "controls-summary")?.label == "state:start:false:200")

    #expect(await host.invokeSemanticAction(.press, on: "direct-mutate-btn"))
    #expect(await host.invokeSemanticAction(.press, on: "compact-toggle"))
    #expect(await host.invokeSemanticAction(.increment, on: "width-slider"))
    _ = await host.commit(at: 0.1)

    #expect(
      host.semanticTree.node(forKey: "controls-summary")?.label
        == "state:mutated-directly:true:250"
    )
    #expect(provider.loadRaw(forKey: "directName") == Array("\"mutated-directly\"".utf8))
    #expect(provider.loadRaw(forKey: "compactFlag") == Array("true".utf8))
    #expect(provider.loadRaw(forKey: "panelWidth") == Array("250".utf8))
  }
}
