import Observation
import SerenaCore
import SerenaMacros
import Synchronization
import Testing

@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

// MARK: - Compiled @Entry Declarations on EnvironmentValues & AppStorageValues

public struct MacroClientConfig: Sendable, Equatable {
  public let retries: Int
  public let region: String

  public init(retries: Int, region: String) {
    self.retries = retries
    self.region = region
  }
}

public struct MacroStoredProfile: Codable, Sendable, Equatable {
  public let name: String
  public let level: Int

  public init(name: String, level: Int) {
    self.name = name
    self.level = level
  }
}

extension EnvironmentValues {
  @Entry var macroEndpoint: String = "https://default.serena.dev"  // trailing comment
  @Entry var macroTelemetryID: String?
  @Entry var macroAuditTag: Optional<String>
  @Entry var macroClientConfig: MacroClientConfig =
    MacroClientConfig(
      retries: 3,
      region: "us-east"
    )
  @Entry var `default`: String = "env-default"
  @Entry var macroEventSink: @Sendable (String) -> Void = { _ in }
  @Entry nonisolated var macroNonisolatedFlag: Bool = true
  @Entry var macroAnyPayload: (any Sendable)?
}

extension AppStorageValues {
  @Entry var macroSidebarWidth: Double = 240.0
  @Entry("prefs.compact") var macroCompactMode: Bool = false
  @Entry var macroLastProject: String?
  @Entry("prefs.accent") var macroAccentName: Optional<String>
  @Entry var `default`: String = "storage-default"
  @Entry("prefs.profile") var macroProfile: MacroStoredProfile = MacroStoredProfile(
    name: "guest", level: 1
  )
  @Entry("prefs.nonisolated") nonisolated var macroNonisolatedStorage: Int = 99

  // Scalar-level string literal encoder round-trip keys (combining marks, raw strings, newlines).
  @Entry("a\"\u{0301}b") var combiningQuoteKey: Int = 1
  @Entry("a\\\u{0301}b") var combiningBackslashKey: Int = 2
  @Entry(#"a\(1)"#) var rawInterpLikeKey: Int = 3
  @Entry(##"a\#(1)"##) var multiPoundInterpLikeKey: Int = 4
  @Entry(#"a\"#) var trailingBackslashRawKey: Int = 5
  @Entry("a\u{2028}b") var lineSeparatorKey: Int = 6
  @Entry("a\u{0085}b") var nextLineKey: Int = 7
}

// MARK: - Live SerenaAppHost Test Harness Views

@UIActor
@Observable
private final class MacroEnvModel {
  var endpoint = "https://default.serena.dev"
  var telemetryID: String?
  var config = MacroClientConfig(retries: 3, region: "us-east")
  var publicTier = 1
  var fallbackLabel = "env-default"
}

@UIActor
private final class MacroRenderProbe {
  var endpointLabel = ""
  var configLabel = ""
  var editorLabel = ""
  var mirrorLabel = ""
  var sidebarLabel = ""
  var emitEvent: (@UIActor () -> Void)?
  var toggleCompact: (@UIActor () -> Void)?
  var setProject: (@UIActor (String?) -> Void)?
  var upgradeProfile: (@UIActor () -> Void)?
  var widenSidebar: (@UIActor () -> Void)?
}

private struct EndpointReaderView: View {
  @Environment(\.macroEndpoint) private var endpoint
  @Environment(\.macroTelemetryID) private var telemetryID
  @Environment(\.macroAuditTag) private var auditTag
  @Environment(\.macroPublicTier) private var tier
  @Environment(\.`default`) private var fallbackLabel
  let probe: MacroRenderProbe

  var body: some View {
    let text =
      "env:\(endpoint)|\(telemetryID ?? "nil")|\(auditTag ?? "nil")|\(tier)|\(fallbackLabel)"
    probe.endpointLabel = text
    return Text(text).id("env-endpoint-label")
  }
}

private struct SinkReaderView: View {
  @Environment(\.macroEndpoint) private var endpoint
  @Environment(\.macroPublicTier) private var tier
  @Environment(\.macroEventSink) private var sink
  let probe: MacroRenderProbe

  var body: some View {
    let capturedEndpoint = endpoint
    let capturedTier = tier
    let capturedSink = sink
    probe.emitEvent = {
      capturedSink("emit:\(capturedEndpoint):\(capturedTier)")
    }
    return Text("sink").id("env-sink-label")
  }
}

private struct ConfigReaderView: View {
  @Environment(\.macroClientConfig) private var config
  let probe: MacroRenderProbe

  var body: some View {
    let text = "cfg:\(config.region):\(config.retries)"
    probe.configLabel = text
    return Text(text).id("env-config-label")
  }
}

private struct MacroEnvHarnessView: View {
  let model: MacroEnvModel
  let probe: MacroRenderProbe
  let onSink: @Sendable (String) -> Void

  var body: some View {
    VStack {
      ObservedSubtree(id: "endpoint-sub") {
        EndpointReaderView(probe: probe)
      }
      ObservedSubtree(id: "config-sub") {
        ConfigReaderView(probe: probe)
      }
      ObservedSubtree(id: "sink-sub") {
        SinkReaderView(probe: probe)
      }
    }
    .environment(\.macroEndpoint, model.endpoint)
    .environment(\.macroTelemetryID, model.telemetryID)
    .environment(\.macroClientConfig, model.config)
    .environment(\.macroPublicTier, model.publicTier)
    .environment(\.`default`, model.fallbackLabel)
    .environment(\.macroEventSink, onSink)
  }
}

private struct MacroStorageEditorView: View {
  @AppStorage(\.macroCompactMode) private var compactMode: Bool
  @AppStorage(\.macroLastProject) private var lastProject: String?
  @AppStorage(\.macroProfile) private var profile: MacroStoredProfile
  let probe: MacroRenderProbe

  var body: some View {
    let text =
      "editor:\(compactMode):\(lastProject ?? "nil"):\(profile.name):\(profile.level)"
    let compactBinding = $compactMode
    let projectBinding = $lastProject
    let profileBinding = $profile
    probe.editorLabel = text
    probe.toggleCompact = { compactBinding.wrappedValue.toggle() }
    probe.setProject = { projectBinding.wrappedValue = $0 }
    probe.upgradeProfile = {
      profileBinding.wrappedValue = MacroStoredProfile(name: "ada", level: 9)
    }
    return Text(text).id("macro-editor-label")
  }
}

private struct MacroStorageMirrorView: View {
  @AppStorage(\.macroCompactMode) private var compactMode: Bool
  @AppStorage(\.macroLastProject) private var lastProject: String?
  @AppStorage(\.macroProfile) private var profile: MacroStoredProfile
  let probe: MacroRenderProbe

  var body: some View {
    let text =
      "mirror:\(compactMode):\(lastProject ?? "nil"):\(profile.name):\(profile.level)"
    probe.mirrorLabel = text
    return Text(text).id("macro-mirror-label")
  }
}

private struct MacroStorageSidebarView: View {
  @AppStorage(\.macroSidebarWidth) private var sidebarWidth: Double
  @AppStorage(\.macroAccentName) private var accentName: String?
  @AppStorage(\.`default`) private var fallbackName: String
  let probe: MacroRenderProbe

  var body: some View {
    let text = "sidebar:\(Int(sidebarWidth)):\(accentName ?? "nil"):\(fallbackName)"
    let widthBinding = $sidebarWidth
    probe.sidebarLabel = text
    probe.widenSidebar = { widthBinding.wrappedValue = 320.0 }
    return Text(text).id("macro-sidebar-label")
  }
}

private struct MacroStorageHarnessView: View {
  let probe: MacroRenderProbe

  var body: some View {
    VStack {
      ObservedSubtree(id: "storage-editor") { MacroStorageEditorView(probe: probe) }
      ObservedSubtree(id: "storage-mirror") { MacroStorageMirrorView(probe: probe) }
      ObservedSubtree(id: "storage-sidebar") { MacroStorageSidebarView(probe: probe) }
    }
  }
}

// MARK: - Live Runtime Integration Tests

@Suite("SerenaMacros — @Entry Live Runtime Integration")
struct EntryMacroRuntimeTests {
  private static func makeTempDir(tag: String) throws -> String {
    let suffix = UInt64.random(in: 100_000...999_999)
    let base = FileManager.default.temporaryDirectory.path
    let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
    let dir = "\(trimmed)/serena-p48-macros-\(tag)-\(suffix)"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
  }

  @Test("EnvironmentValues stays 8 bytes and EnvironmentDependency stays <= 32 bytes with @Entry")
  func environmentMemoryLayoutInvariants() {
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
  }

  @Test("Scalar-escaped AppStorage keys, nonisolated entries, and existential defaults round-trip")
  @UIActor
  func scalarEscapedKeysAndAdvancedEntriesRoundTrip() {
    var env = EnvironmentValues()
    #expect(env.macroNonisolatedFlag == true)
    env.macroNonisolatedFlag = false
    #expect(env.macroNonisolatedFlag == false)
    #expect(env.macroAnyPayload == nil)
    env.macroAnyPayload = "existential-value"
    #expect((env.macroAnyPayload as? String) == "existential-value")

    let store = MemoryAppStorageProvider()
    #expect(AppStorage(\.macroNonisolatedStorage, store: store).key == "prefs.nonisolated")

    let combiningQuote = AppStorage(\.combiningQuoteKey, store: store)
    #expect(Array(combiningQuote.key.unicodeScalars) == Array("a\"\u{0301}b".unicodeScalars))

    let combiningBackslash = AppStorage(\.combiningBackslashKey, store: store)
    #expect(
      Array(combiningBackslash.key.unicodeScalars) == Array("a\\\u{0301}b".unicodeScalars)
    )

    let rawInterp = AppStorage(\.rawInterpLikeKey, store: store)
    #expect(rawInterp.key == #"a\(1)"#)

    let multiPoundInterp = AppStorage(\.multiPoundInterpLikeKey, store: store)
    #expect(multiPoundInterp.key == ##"a\#(1)"##)

    let trailingBackslash = AppStorage(\.trailingBackslashRawKey, store: store)
    #expect(trailingBackslash.key == #"a\"#)

    let lineSep = AppStorage(\.lineSeparatorKey, store: store)
    #expect(Array(lineSep.key.unicodeScalars) == Array("a\u{2028}b".unicodeScalars))

    let nextLine = AppStorage(\.nextLineKey, store: store)
    #expect(Array(nextLine.key.unicodeScalars) == Array("a\u{0085}b".unicodeScalars))

    // Live write/read round-trip through MemoryAppStorageProvider on a combining-mark key.
    combiningQuote.wrappedValue = 77
    #expect(combiningQuote.wrappedValue == 77)
    #expect(store.loadRaw(forKey: "a\"\u{0301}b") != nil)
  }

  @Test("EnvironmentValues @Entry defaults, overrides, and per-key ObservedSubtree invalidation")
  @UIActor
  func environmentValuesEntryLiveRuntime() async throws {
    let fresh = EnvironmentValues()
    #expect(fresh.macroEndpoint == "https://default.serena.dev")
    #expect(fresh.macroTelemetryID == nil)
    #expect(fresh.macroAuditTag == nil)
    #expect(fresh.macroClientConfig == MacroClientConfig(retries: 3, region: "us-east"))
    #expect(fresh.macroPublicTier == 1)
    #expect(fresh.`default` == "env-default")

    let model = MacroEnvModel()
    let probe = MacroRenderProbe()
    let sinkEvents = Mutex<[String]>([])
    let host = await SerenaAppHost.start(
      root: MacroEnvHarnessView(model: model, probe: probe) { event in
        sinkEvents.withLock { $0.append(event) }
      }
    )
    _ = await host.commit(at: 0.0)

    #expect(probe.endpointLabel == "env:https://default.serena.dev|nil|nil|1|env-default")
    #expect(probe.configLabel == "cfg:us-east:3")
    #expect(host.semanticTreeJSON().contains("cfg:us-east:3"))
    #expect(host.evaluationCount(forSubtree: "endpoint-sub") == 1)
    #expect(host.evaluationCount(forSubtree: "config-sub") == 1)

    // Mutate endpoint, telemetryID, publicTier, and backtick `default`: only endpoint-sub updates.
    model.endpoint = "https://prod.serena.dev"
    model.telemetryID = "tel-42"
    model.publicTier = 5
    model.fallbackLabel = "env-override"
    _ = await host.commit(at: 0.1)

    #expect(probe.endpointLabel == "env:https://prod.serena.dev|tel-42|nil|5|env-override")
    #expect(host.evaluationCount(forSubtree: "endpoint-sub") == 2)
    #expect(host.evaluationCount(forSubtree: "config-sub") == 1)

    // Invoke the @Entry closure action and verify it captured the updated environment values.
    let emit = try #require(probe.emitEvent)
    emit()
    #expect(sinkEvents.withLock { $0 } == ["emit:https://prod.serena.dev:5"])

    // Mutate Sendable struct config: only config-sub re-evaluates; endpoint-sub stays cached.
    model.config = MacroClientConfig(retries: 7, region: "eu-west")
    _ = await host.commit(at: 0.2)

    #expect(probe.configLabel == "cfg:eu-west:7")
    #expect(host.evaluationCount(forSubtree: "endpoint-sub") == 2)
    #expect(host.evaluationCount(forSubtree: "config-sub") == 2)
  }

  @Test("AppStorageValues @Entry reactivity, custom keys, nil defaults, and zero over-invalidation")
  @UIActor
  func appStorageEntryMemoryReactivity() async throws {
    let provider = MemoryAppStorageProvider()

    #expect(AppStorage(\.macroSidebarWidth, store: provider).key == "macroSidebarWidth")
    #expect(AppStorage(\.macroCompactMode, store: provider).key == "prefs.compact")
    #expect(AppStorage(\.macroLastProject, store: provider).key == "macroLastProject")
    #expect(AppStorage(\.macroAccentName, store: provider).key == "prefs.accent")
    #expect(AppStorage(\.`default`, store: provider).key == "default")
    #expect(AppStorage(\.macroProfile, store: provider).key == "prefs.profile")

    let probe = MacroRenderProbe()
    let host = await SerenaAppHost.start(
      root: MacroStorageHarnessView(probe: probe),
      appStorageProvider: provider
    )
    _ = await host.commit(at: 0.0)

    #expect(probe.editorLabel == "editor:false:nil:guest:1")
    #expect(probe.mirrorLabel == "mirror:false:nil:guest:1")
    #expect(probe.sidebarLabel == "sidebar:240:nil:storage-default")
    #expect(host.evaluationCount(forSubtree: "storage-editor") == 1)
    #expect(host.evaluationCount(forSubtree: "storage-mirror") == 1)
    #expect(host.evaluationCount(forSubtree: "storage-sidebar") == 1)

    // Mutate custom-key @Entry("prefs.compact") & optional @Entry: only matching subtrees update.
    let toggleCompact = try #require(probe.toggleCompact)
    let setProject = try #require(probe.setProject)
    toggleCompact()
    setProject("serena-studio")
    _ = await host.commit(at: 0.1)

    #expect(probe.editorLabel == "editor:true:serena-studio:guest:1")
    #expect(probe.mirrorLabel == "mirror:true:serena-studio:guest:1")
    #expect(host.semanticTreeJSON().contains("mirror:true:serena-studio:guest:1"))
    #expect(host.evaluationCount(forSubtree: "storage-editor") == 2)
    #expect(host.evaluationCount(forSubtree: "storage-mirror") == 2)
    #expect(host.evaluationCount(forSubtree: "storage-sidebar") == 1)
    #expect(provider.loadRaw(forKey: "prefs.compact") != nil)
    #expect(provider.loadRaw(forKey: "macroLastProject") != nil)

    // Clearing optional implicit-nil @Entry removes the underlying persisted key cleanly.
    let clearProject = try #require(probe.setProject)
    clearProject(nil)
    _ = await host.commit(at: 0.2)
    #expect(probe.mirrorLabel == "mirror:true:nil:guest:1")
    #expect(provider.loadRaw(forKey: "macroLastProject") == nil)
    #expect(host.evaluationCount(forSubtree: "storage-sidebar") == 1)
  }

  @Test("AppStorageValues @Entry round-trips durably through FileAppStorageProvider across hosts")
  @UIActor
  func appStorageEntryFilePersistenceRoundTrip() async throws {
    let dir = try Self.makeTempDir(tag: "file-roundtrip")
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let filePath = "\(dir)/preferences.json"

    do {
      let writer = FileAppStorageProvider(filePath: filePath, debounceMs: 0)
      let probe = MacroRenderProbe()
      let host = await SerenaAppHost.start(
        root: MacroStorageHarnessView(probe: probe),
        appStorageProvider: writer
      )
      _ = await host.commit(at: 0.0)

      let toggleCompact = try #require(probe.toggleCompact)
      let setProject = try #require(probe.setProject)
      let upgradeProfile = try #require(probe.upgradeProfile)
      let widenSidebar = try #require(probe.widenSidebar)
      toggleCompact()
      setProject("serena-studio")
      upgradeProfile()
      widenSidebar()
      _ = await host.commit(at: 0.1)

      #expect(writer.diskFlushCount >= 4)
      #expect(!writer.hasPendingWrites)
    }

    // Reopen from disk in a brand-new FileAppStorageProvider and fresh SerenaAppHost.
    let reader = FileAppStorageProvider(filePath: filePath, debounceMs: 0)
    let reloadedProbe = MacroRenderProbe()
    let reloadedHost = await SerenaAppHost.start(
      root: MacroStorageHarnessView(probe: reloadedProbe),
      appStorageProvider: reader
    )
    _ = await reloadedHost.commit(at: 0.0)

    #expect(reloadedProbe.mirrorLabel == "mirror:true:serena-studio:ada:9")
    #expect(reloadedProbe.sidebarLabel == "sidebar:320:nil:storage-default")
    #expect(
      reader.allKeys == ["macroLastProject", "macroSidebarWidth", "prefs.compact", "prefs.profile"]
    )
  }
}
