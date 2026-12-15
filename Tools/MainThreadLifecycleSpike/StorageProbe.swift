private import SerenaCore
private import SerenaDesktop
private import SerenaHost
private import SerenaHostSPI
private import SerenaUI
private import Synchronization

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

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

/// Exercise native Thread 0 with a fresh SDL driver and no scheduled debounce flush.
func desktopWindowLoopMetadataAndFlush() throws {
  let root = FileManager.default.temporaryDirectory
  let dir = root.appendingPathComponent("serena-storage-\(UUID().uuidString)").path
  try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(atPath: dir) }
  let prefsPath = "\(dir)/preferences.json"
  // Keep the debounce beyond the loop deadline so only lifecycle events can flush the write.
  let fileProvider = FileAppStorageProvider(filePath: prefsPath, debounceMs: 120_000)
  let seenMeta = Mutex<AppMetadata?>(nil)
  let seenPhases = Mutex<[ScenePhase]>([])

  #if os(macOS)
    let driver = "cocoa"
  #else
    let driver = "dummy"
  #endif
  let controller = DesktopAppController()
  let options = DesktopLaunchOptions(
    preferNativeWebGPU: false,
    visible: false,
    videoDriverOverride: driver,
    enableAccessibility: false,
    maxDurationSeconds: 6,
    appStorageProvider: fileProvider
  )
  let stats = try DesktopAppLauncher.run(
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
        guard let handle = handles.first else { preconditionFailure("Missing window") }
        handle.host.enqueueSynthetic(.scenePhaseChange(.background))
      }
    ),
    controller: controller,
    windowFactory: { config in
      try SDL3WindowHost(config: config, visible: false, videoDriverOverride: driver)
    }
  )

  precondition(stats.videoDriver == driver)
  precondition(seenMeta.withLock { $0 }?.identifier == "com.acme.desktop.p46")
  precondition(seenPhases.withLock { $0.contains(.background) })
  precondition(!fileProvider.hasPendingWrites)
  precondition(fileProvider.diskFlushCount >= 1)

  let reloaded = FileAppStorageProvider(filePath: prefsPath, debounceMs: 0)
  precondition(reloaded.loadRaw(forKey: "loopValue") == Array("\"persisted-by-loop\"".utf8))
}
