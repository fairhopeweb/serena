import SerenaA11y
import SerenaCore
import SerenaDesktop
import SerenaHost
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

private struct CompactSidebarKey: AppStorageKey {
  static let key = "compactSidebar"
  static let defaultValue: Bool = false
}

private struct SidebarWidthKey: AppStorageKey {
  static let key = "sidebarWidth"
  static let defaultValue: Double = 240.0
}

extension AppStorageValues {
  fileprivate var sidebarWidth: Double {
    get { self[SidebarWidthKey.self] }
    set { self[SidebarWidthKey.self] = newValue }
  }
}

private struct AppStorageEditorView: View {
  @AppStorage("username") private var username: String = "anonymous"
  @AppStorage(CompactSidebarKey.self) private var compactSidebar: Bool
  @AppStorage(\.sidebarWidth) private var sidebarWidth: Double

  var body: some View {
    VStack {
      Button("Set Alice") {
        $username.wrappedValue = "alice"
      }.id("set-alice")
      Button("Toggle Compact") {
        $compactSidebar.wrappedValue.toggle()
      }.id("toggle-compact")
      Button("Widen Sidebar") {
        $sidebarWidth.wrappedValue = 320.0
      }.id("widen-sidebar")
      Text("editor:\(username):\(compactSidebar):\(Int(sidebarWidth))").id("editor-text")
    }
  }
}

private struct AppStorageMirrorView: View {
  @AppStorage("username") private var username: String = "anonymous"
  @AppStorage(CompactSidebarKey.self) private var compactSidebar: Bool
  @AppStorage(\.sidebarWidth) private var sidebarWidth: Double

  var body: some View {
    Text("mirror:\(username):\(compactSidebar):\(Int(sidebarWidth))").id("mirror-text")
  }
}

private struct AppStorageUnrelatedSiblingView: View {
  @AppStorage("independentKey") private var independent: Int = 7

  var body: some View {
    Text("unrelated:\(independent)").id("unrelated-text")
  }
}

private struct CrossViewStorageHarness: View {
  var body: some View {
    VStack {
      ObservedSubtree(id: "editor") { AppStorageEditorView() }
      ObservedSubtree(id: "mirror") { AppStorageMirrorView() }
      ObservedSubtree(id: "unrelated") { AppStorageUnrelatedSiblingView() }
    }
  }
}

private struct ScenePhaseObserverView: View {
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.deviceClass) private var deviceClass
  @Environment(\.appMetadata) private var appMetadata
  let onTransition: @AppActor (ScenePhase, ScenePhase) -> Void

  var body: some View {
    Text("phase:\(scenePhase):\(deviceClass):\(appMetadata.identifier)")
      .id("phase-label")
      .onChange(of: scenePhase) { oldPhase, newPhase in
        onTransition(oldPhase, newPhase)
      }
  }
}

private struct StaticSiblingView: View {
  var body: some View {
    Text("static-sibling").id("static-sibling")
  }
}

private struct LifecycleHarnessView: View {
  let onTransition: @AppActor (ScenePhase, ScenePhase) -> Void

  var body: some View {
    VStack {
      ObservedSubtree(id: "phase-reader") {
        ScenePhaseObserverView(onTransition: onTransition)
      }
      ObservedSubtree(id: "static-sibling") {
        StaticSiblingView()
      }
    }
  }
}

private struct DesktopLoopProbeView: View {
  @Environment(\.appMetadata) private var meta
  @Environment(\.scenePhase) private var phase
  @AppStorage("loopValue") private var loopValue: String = "init"
  let onMeta: @Sendable (AppMetadata) -> Void
  let onPhase: @Sendable (ScenePhase) -> Void

  var body: some View {
    let currentMeta = meta
    let currentPhase = phase
    let binding = $loopValue
    Text("desktop:\(loopValue):\(phase)")
      .id("desktop-label")
      .onAppear {
        onMeta(currentMeta)
        binding.wrappedValue = "persisted-by-loop"
      }
      .onChange(of: currentPhase) { _, next in
        onPhase(next)
      }
  }
}

private struct LifecycleTestApp: App {
  let onMeta: @Sendable (AppMetadata) -> Void
  let onPhase: @Sendable (ScenePhase) -> Void

  init() {
    self.onMeta = { _ in }
    self.onPhase = { _ in }
  }

  init(
    onMeta: @escaping @Sendable (AppMetadata) -> Void,
    onPhase: @escaping @Sendable (ScenePhase) -> Void
  ) {
    self.onMeta = onMeta
    self.onPhase = onPhase
  }

  var metadata: AppMetadata? {
    AppMetadata(
      identifier: "com.acme.desktop.p46",
      displayName: "P46 Desktop",
      version: "3.1.0",
      build: "31",
      urlSchemes: ["p46"]
    )
  }

  var body: some Scene {
    Window("P46", id: "main") {
      DesktopLoopProbeView(onMeta: onMeta, onPhase: onPhase)
    }
  }
}

@Suite("Phase 46 — @AppStorage, FileAppStorageProvider, & Lifecycle Environment")
struct Phase46AppStorageAndLifecycleTests {
  init() { ensureTestGPUBackendRegistered() }

  private static func makeTempDir(tag: String) throws -> String {
    let suffix = UInt64.random(in: 100_000...999_999)
    let base = FileManager.default.temporaryDirectory.path
    let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
    let dir = "\(trimmed)/serena-p46-ui-\(tag)-\(suffix)"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
  }

  @Test("EnvironmentValues stays 8 bytes and EnvironmentDependency stays <= 32 bytes")
  func environmentMemoryLayoutInvariants() {
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
  }

  @Test(
    "FileAppStorageProvider persists atomically, coalesces debounced writes, and flushes on deinit")
  func fileAppStoragePersistenceAndDebounce() async throws {
    let dir = try Self.makeTempDir(tag: "file-persist")
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let filePath = "\(dir)/preferences.json"

    // Immediate mode (debounceMs == 0) persists across fresh instances with no leftover .tmp files.
    do {
      let writer = FileAppStorageProvider(filePath: filePath, debounceMs: 0)
      try writer.saveRaw(Array("\"nord\"".utf8), forKey: "theme")
      try writer.saveRaw(Array("42".utf8), forKey: "count")
      #expect(writer.diskFlushCount == 2)
    }
    let dirEntries = try FileManager.default.contentsOfDirectory(atPath: dir)
    #expect(dirEntries == ["preferences.json"])

    let reader = FileAppStorageProvider(filePath: filePath, debounceMs: 0)
    #expect(reader.loadRaw(forKey: "theme") == Array("\"nord\"".utf8))
    #expect(reader.loadRaw(forKey: "count") == Array("42".utf8))

    // Wait for actual publication while the provider is alive, not its deinit fallback.
    let debouncedPath = "\(dir)/debounced.json"
    do {
      let debounced = FileAppStorageProvider(filePath: debouncedPath, debounceMs: 25)
      for i in 1...50 {
        try debounced.saveRaw(Array("\(i)".utf8), forKey: "slider")
      }
      let deadline = ContinuousClock.now + .seconds(10)
      while debounced.hasPendingWrites && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(!debounced.hasPendingWrites)
      #expect(debounced.diskFlushCount >= 1)
    }
    let verifyDebounced = FileAppStorageProvider(filePath: debouncedPath, debounceMs: 0)
    #expect(verifyDebounced.loadRaw(forKey: "slider") == Array("50".utf8))

    // deinit flushes pending debounced writes even with a long debounce timer.
    let deinitPath = "\(dir)/deinit-flush.json"
    do {
      let shortLived = FileAppStorageProvider(filePath: deinitPath, debounceMs: 5_000)
      try shortLived.saveRaw(Array("true".utf8), forKey: "savedOnDeinit")
      #expect(shortLived.hasPendingWrites)
    }
    let verifyDeinit = FileAppStorageProvider(filePath: deinitPath, debounceMs: 0)
    #expect(verifyDeinit.loadRaw(forKey: "savedOnDeinit") == Array("true".utf8))

    // Invalid keys are rejected cleanly.
    let validator = FileAppStorageProvider(filePath: "\(dir)/keys.json", debounceMs: 0)
    #expect(throws: AppStorageError.self) { try validator.saveRaw([1], forKey: "") }
    #expect(throws: AppStorageError.self) { try validator.saveRaw([1], forKey: "bad\0key") }
    #expect(throws: AppStorageError.self) {
      try validator.saveRaw([1], forKey: String(repeating: "x", count: 257))
    }
  }

  @Test("FileAppStorageProvider recovers from corrupt JSON and @AppStorage survives schema drift")
  @AppActor
  func corruptionRecoveryAndSchemaDrift() throws {
    let dir = try Self.makeTempDir(tag: "corrupt")
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let filePath = "\(dir)/preferences.json"

    // Corrupt JSON is quarantined to preferences.json.corrupt and future writes succeed cleanly.
    try Data("{corrupt-json".utf8).write(to: URL(fileURLWithPath: filePath))
    let recovered = FileAppStorageProvider(filePath: filePath, debounceMs: 0)
    #expect(recovered.allKeys.isEmpty)
    #expect(FileManager.default.fileExists(atPath: "\(filePath).corrupt"))
    try recovered.saveRaw(Array("\"clean\"".utf8), forKey: "status")

    let reloaded = FileAppStorageProvider(filePath: filePath, debounceMs: 0)
    #expect(reloaded.loadRaw(forKey: "status") == Array("\"clean\"".utf8))

    // Schema drift on one key returns defaultValue without corrupting sibling keys.
    let driftProvider = MemoryAppStorageProvider()
    try driftProvider.saveRaw(Array("\"not-an-integer\"".utf8), forKey: "count")
    try driftProvider.saveRaw(Array("\"nord\"".utf8), forKey: "siblingTheme")

    let countStorage = AppStorage<Int>(wrappedValue: 99, "count", store: driftProvider)
    let themeStorage = AppStorage<String>(
      wrappedValue: "light", "siblingTheme", store: driftProvider)
    #expect(countStorage.wrappedValue == 99)
    #expect(themeStorage.wrappedValue == "nord")
    // Sibling key remains untouched in underlying provider.
    #expect(driftProvider.loadRaw(forKey: "siblingTheme") == Array("\"nord\"".utf8))

    // Optional @AppStorage with nil default removes key; non-nil default preserves explicit nil.
    let optNil = AppStorage<String?>("optNil", store: driftProvider)
    #expect(optNil.wrappedValue == nil)
    optNil.wrappedValue = "hello"
    #expect(optNil.wrappedValue == "hello")
    optNil.wrappedValue = nil
    #expect(optNil.wrappedValue == nil)
    #expect(driftProvider.loadRaw(forKey: "optNil") == nil)

    let optDefault = AppStorage<String?>(wrappedValue: "guest", "optDefault", store: driftProvider)
    #expect(optDefault.wrappedValue == "guest")
    optDefault.wrappedValue = nil
    #expect(optDefault.wrappedValue == nil)
  }

  @Test("Cross-view @AppStorage stays synchronized with zero sibling over-invalidation")
  @AppActor
  func crossViewAppStorageReactivity() async throws {
    let provider = MemoryAppStorageProvider()
    let host = await SerenaAppHost.start(
      root: CrossViewStorageHarness(),
      appStorageProvider: provider
    )
    _ = await host.commit(at: 0.0)

    #expect(host.semanticTree.node(forKey: "editor-text")?.label == "editor:anonymous:false:240")
    #expect(host.semanticTree.node(forKey: "mirror-text")?.label == "mirror:anonymous:false:240")
    #expect(host.semanticTree.node(forKey: "unrelated-text")?.label == "unrelated:7")
    #expect(host.evaluationCount(forSubtree: "editor") == 1)
    #expect(host.evaluationCount(forSubtree: "mirror") == 1)
    #expect(host.evaluationCount(forSubtree: "unrelated") == 1)

    // Mutate string-keyed @AppStorage via $binding inside editor view.
    #expect(await host.invokeSemanticAction(.press, on: "set-alice"))
    _ = await host.commit(at: 0.1)
    #expect(host.semanticTree.node(forKey: "editor-text")?.label == "editor:alice:false:240")
    #expect(host.semanticTree.node(forKey: "mirror-text")?.label == "mirror:alice:false:240")
    #expect(host.evaluationCount(forSubtree: "editor") == 2)
    #expect(host.evaluationCount(forSubtree: "mirror") == 2)
    #expect(host.evaluationCount(forSubtree: "unrelated") == 1)

    // Mutate AppStorageKey-typed @AppStorage and KeyPath<AppStorageValues, Double>.
    #expect(await host.invokeSemanticAction(.press, on: "toggle-compact"))
    #expect(await host.invokeSemanticAction(.press, on: "widen-sidebar"))
    _ = await host.commit(at: 0.2)
    #expect(host.semanticTree.node(forKey: "editor-text")?.label == "editor:alice:true:320")
    #expect(host.semanticTree.node(forKey: "mirror-text")?.label == "mirror:alice:true:320")
    #expect(host.evaluationCount(forSubtree: "unrelated") == 1)
  }

  @Test("scenePhase, deviceClass, and appMetadata propagate with background storage flush")
  @AppActor
  func scenePhaseDeviceClassMetadataAndBackgroundFlush() async throws {
    let provider = MemoryAppStorageProvider()
    let scopedProvider = MemoryAppStorageProvider()
    let transitions = Mutex<[(ScenePhase, ScenePhase)]>([])
    let metadata = AppMetadata(
      identifier: "com.acme.lifecycle",
      displayName: "Lifecycle Demo",
      version: "1.5.0",
      build: "15",
      urlSchemes: ["lifecycle"]
    )

    let root = LifecycleHarnessView { oldPhase, newPhase in
      transitions.withLock { $0.append((oldPhase, newPhase)) }
    }
    .appMetadata(metadata)
    .appStorageProvider(scopedProvider)
    .environment(\.deviceClass, .phone)

    let host = await SerenaAppHost.start(root: root, appStorageProvider: provider)
    _ = await host.commit(at: 0.0)

    #expect(host.environment.scenePhase == .active)
    #expect(host.environment.deviceClass == .desktop)
    #expect(
      host.semanticTree.node(forKey: "phase-label")?.label
        == "phase:active:phone:com.acme.lifecycle"
    )
    #expect(host.evaluationCount(forSubtree: "phase-reader") == 1)
    #expect(host.evaluationCount(forSubtree: "static-sibling") == 1)

    // Transition active -> inactive: updates reader, leaves static sibling untouched, no flush yet.
    try await host.dispatch(.scenePhaseChange(.inactive), at: 0.1)
    _ = await host.commit(at: 0.1)
    #expect(host.environment.scenePhase == .inactive)
    #expect(provider.flushCount == 0)
    #expect(scopedProvider.flushCount == 0)
    #expect(host.evaluationCount(forSubtree: "phase-reader") == 2)
    #expect(host.evaluationCount(forSubtree: "static-sibling") == 1)

    // Transition inactive -> background: fires onChange AND flushes both host & view providers.
    try await host.dispatch(.scenePhaseChange(.background), at: 0.2)
    _ = await host.commit(at: 0.2)
    #expect(host.environment.scenePhase == .background)
    #expect(provider.flushCount == 1)
    #expect(scopedProvider.flushCount == 1)
    #expect(host.evaluationCount(forSubtree: "phase-reader") == 3)
    #expect(host.evaluationCount(forSubtree: "static-sibling") == 1)

    let recorded = transitions.withLock { $0 }
    #expect(recorded.count == 2)
    #expect(recorded[0] == (.active, .inactive))
    #expect(recorded[1] == (.inactive, .background))
  }

  @Test("DesktopWindowLoop resolves App.metadata, propagates scenePhase, and flushes on close")
  func desktopWindowLoopMetadataAndFlush() async throws {
    let dir = try Self.makeTempDir(tag: "desktop-loop")
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let prefsPath = "\(dir)/preferences.json"
    // Keep the debounce beyond the loop deadline so only lifecycle events can flush the write.
    let fileProvider = FileAppStorageProvider(filePath: prefsPath, debounceMs: 120_000)
    let seenMeta = Mutex<AppMetadata?>(nil)
    let seenPhases = Mutex<[ScenePhase]>([])

    let controller = DesktopAppController()
    let options = DesktopLaunchOptions(
      preferNativeWebGPU: false,
      visible: false,
      videoDriverOverride: "dummy",
      enableAccessibility: false,
      maxDurationSeconds: 60.0,
      appStorageProvider: fileProvider
    )
    _ = try await runOffCooperativePool(name: "test.p46.metadataFlush") {
      try DesktopAppLauncher.run(
        makeApp: {
          LifecycleTestApp(
            onMeta: { m in seenMeta.withLock { $0 = m } },
            onPhase: { phase in
              seenPhases.withLock { $0.append(phase) }
              if phase == .background { controller.requestStop() }
            }
          )
        },
        options: options,
        hooks: DesktopLoopHooks(
          // Queue after the initial commit, before the event pump can block waiting for a wake.
          onBeforeEventLoopStart: { handles, _ in
            let handle = try #require(handles.first)
            handle.host.enqueueSynthetic(.scenePhaseChange(.background))
          }
        ),
        controller: controller,
        windowFactory: { config in
          try SDL3WindowHost(config: config, visible: false, videoDriverOverride: "dummy")
        }
      )
    }

    #expect(seenMeta.withLock { $0 }?.identifier == "com.acme.desktop.p46")
    #expect(seenPhases.withLock { $0.contains(.background) })
    #expect(!fileProvider.hasPendingWrites)
    #expect(fileProvider.diskFlushCount >= 1)

    let reloaded = FileAppStorageProvider(filePath: prefsPath, debounceMs: 0)
    #expect(reloaded.loadRaw(forKey: "loopValue") == Array("\"persisted-by-loop\"".utf8))
  }
}
