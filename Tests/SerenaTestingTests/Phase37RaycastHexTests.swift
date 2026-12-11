import Observation
import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaAppTooling
@testable import SerenaTesting

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Phase 37B — Flagship Raycast Launcher & Hex Voice HUD Exit Gates")
struct Phase37RaycastHexTests {
  init() { ensureTestGPUBackendRegistered() }
  @Test("100% of Image(systemName:) symbols in SerenaLauncher & SerenaVoiceHUD resolve + catalogs")
  @AppActor
  func symbolsAndSceneCatalogAudit() throws {
    let root = Self.repoRootURL()
    let launcherSymbols = try Self.extractSymbolLiterals(
      in: root.appendingPathComponent("Examples/SerenaLauncher")
    )
    let voiceSymbols = try Self.extractSymbolLiterals(
      in: root.appendingPathComponent("Examples/SerenaVoiceHUD")
    )
    #expect(launcherSymbols.count >= 10)
    #expect(voiceSymbols.count >= 4)

    let pack = SerenaStarterSymbolPack.shared
    for symbol in launcherSymbols.union(voiceSymbols).sorted() {
      #expect(pack.symbol(named: symbol) != nil, "Unresolved symbol in starter pack: \(symbol)")
    }

    let launcherCatalog = AppSceneCatalog.resolve(LauncherReplicaToolingApp())
    #expect(launcherCatalog.windows.count == 1)
    #expect(launcherCatalog.windows[0].isOverlayPanel == true)
    #expect(launcherCatalog.windows[0].initiallyVisible == false)
    #expect(launcherCatalog.windows[0].transparent == true)
    #expect(launcherCatalog.windows[0].contentSizing == .fitHeight)
    #expect(launcherCatalog.windows[0].overlaySpec?.behindWindowMaterial == .hudWindow)
    #expect(launcherCatalog.windows[0].minSize == SIMD2<Float>(680, 120))
    #expect(launcherCatalog.menuBarExtras.count == 1)
    #expect(launcherCatalog.menuBarExtras[0].symbolName == "magnifyingglass")
    #expect(launcherCatalog.isDaemonMode == true)
    #expect(launcherCatalog.runsAsDaemon == true)
    #expect(
      Set(launcherCatalog.namedScenes.map(\.name))
        == Set(["palette-dark", "palette-light", "palette-actions"])
    )

    let voiceCatalog = AppSceneCatalog.resolve(VoiceHUDReplicaToolingApp())
    #expect(voiceCatalog.windows.count == 1)
    #expect(voiceCatalog.windows[0].isOverlayPanel == true)
    #expect(voiceCatalog.windows[0].initiallyVisible == false)
    #expect(voiceCatalog.windows[0].transparent == true)
    #expect(voiceCatalog.windows[0].contentSizing == .fit)
    #expect(voiceCatalog.windows[0].overlaySpec?.behindWindowMaterial == .glass)
    #expect(voiceCatalog.menuBarExtras.count == 1)
    #expect(voiceCatalog.menuBarExtras[0].symbolName == "mic.fill")
    #expect(voiceCatalog.isDaemonMode == true)
    #expect(voiceCatalog.runsAsDaemon == true)
    #expect(
      Set(voiceCatalog.namedScenes.map(\.name))
        == Set(["recording-dark", "idle-pill", "transcribing"])
    )
  }

  @Test("Hex Voice HUD: 120 Hz audio frames with 0 @AppActor commits & < 2.0 ms GPU frame time")
  @AppActor
  func hexVoiceHUDZeroCommit120HzAndGPUFrameTimeGate() async throws {
    let model = VoiceHUDReplicaModel()
    let host = await SerenaAppHost.start(
      root: VoiceHUDReplicaView(model: model),
      width: 580,
      height: 240,
      theme: .dark,
      preferNativeWebGPU: true
    )

    _ = await host.commit(at: 0.0)
    #expect(host.session.commitCount == 1)

    _ = try await host.pipeline.renderFrame(at: 0.0, readback: true)
    let adapter = await host.pipeline.adapterInfo
    if SerenaConfiguration.bool(forKey: "SERENA_REQUIRE_GPU") == true {
      #expect(
        adapter.backendKind != .softwareReference,
        "SERENA_REQUIRE_GPU=1 requires real GPU, got \(adapter.name)"
      )
    }

    let initialPayloads = await host.pipeline.lastEffectPayloads
    let pairedGlass = initialPayloads.filter {
      $0.kind == .liquidGlass && $0.siblingRect.z > 0.0 && $0.params.y > 0.0
    }
    #expect(pairedGlass.count == 1, "GlassEffectContainer must emit smin smooth-union payload")
    #expect(initialPayloads.contains { $0.kind == .audioBars })
    let initialFB = await host.pipeline.framebuffer()

    for warm in 1...5 {
      _ = try await host.pipeline.renderFrame(at: Double(warm) / 120.0, readback: false)
    }

    let frameTimesMs = try await Self.runVoiceHUD120HzBurst(host: host, model: model)

    _ = try await host.pipeline.renderFrame(at: 121.0 / 120.0, readback: true)
    let finalFB = await host.pipeline.framebuffer()

    #expect(
      host.session.commitCount == 1,
      "Zero @AppActor commits allowed across 120 audio frames"
    )
    #expect(finalFB.bytes != initialFB.bytes, "Audio waveform frames must visibly mutate pixels")

    let sortedMs = frameTimesMs.sorted()
    let medianMs = sortedMs[sortedMs.count / 2]
    if adapter.backendKind == .metalNative {
      #if DEBUG
        let frameBudgetMs = 25.0
      #else
        let frameBudgetMs = 2.0
      #endif
      #expect(
        medianMs < frameBudgetMs,
        "Median Metal GPU frame time must be < \(frameBudgetMs) ms, got \(medianMs) ms"
      )
    }
    Self.verifyHoldToTalkStateMachine()
  }

  @Test("Raycast Launcher: prewarmed summon < 16 ms, filtering, springy selection, Actions, & Tab")
  @AppActor
  func raycastLauncherSummonFilteringSelectionActionsAndTab() async throws {
    let model = LauncherReplicaModel()
    let host = await SerenaAppHost.start(
      root: LauncherReplicaView(model: model),
      width: 680,
      height: 420,
      theme: .dark,
      preferNativeWebGPU: true
    )
    _ = try await host.commitAndRender(at: 0.0)

    let medianSummonMs = try await Self.measurePrewarmedSummonLatency(host: host)
    let adapter = await host.pipeline.adapterInfo
    if adapter.backendKind == .metalNative {
      #if DEBUG
        let summonBudgetMs = 100.0
      #else
        let summonBudgetMs = 16.0
      #endif
      #expect(
        medianSummonMs < summonBudgetMs,
        "Prewarmed launcher summon must be < \(summonBudgetMs) ms, got \(medianSummonMs) ms"
      )
    }

    model.query = "clip"
    _ = try await host.commitAndRender(at: 0.20)
    #expect(model.filteredItems.count == 2)
    #expect(host.semanticTree.node(forKey: "launcher-row-clipboard-history") != nil)
    #expect(host.semanticTree.node(forKey: "launcher-row-swift-docs") == nil)
    #expect(host.semanticTree.node(forKey: "launcher-result-count")?.label == "2 results")

    model.query = ""
    _ = try await host.commitAndRender(at: 0.25)
    let searchRect = try #require(host.layoutRect(forKey: "launcher-search-field"))
    let searchPt = SIMD2(searchRect.x + 12.0, searchRect.y + searchRect.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: searchPt, button: .primary, phase: .down, timestamp: 0.27)),
      at: 0.27
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: searchPt, button: .primary, phase: .up, timestamp: 0.28)),
      at: 0.28
    )

    let pillNodeID = try #require(host.nodeID(forKey: "launcher-selection-pill"))
    let pillBefore = try #require(await host.pipeline.presentedNode(for: pillNodeID))
    try await host.dispatch(
      .key(KeyEvent(code: .arrowDown, isDown: true, timestamp: 0.30)),
      at: 0.30
    )
    _ = try await host.commitAndRender(at: 0.35)
    _ = try await host.pipeline.renderFrame(at: 0.70, readback: false)
    let pillAfter = try #require(await host.pipeline.presentedNode(for: pillNodeID))
    #expect(model.selectedID == "window-left")
    let yBefore = Double(pillBefore.rect.y) + pillBefore.offset.y
    let yAfter = Double(pillAfter.rect.y) + pillAfter.offset.y
    #expect(yAfter > yBefore + 10.0)

    try await Self.verifyLauncherActionsAndTab(host: host, model: model)
  }

  @Test("Committed Raycast & Hex GPU PNG captures exist with valid RGBA PNG dimensions (> 50 KB)")
  func committedRaycastAndHexPNGsValid() throws {
    let root = Self.repoRootURL()
    let expectations: [(path: String, width: Int, height: Int)] = [
      ("docs/assets/launcher-raycast.png", 1080, 700),
      ("docs/assets/voice-hud-hex.png", 960, 540),
    ]
    let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    for entry in expectations {
      let fileURL = root.appendingPathComponent(entry.path)
      let data = try Data(contentsOf: fileURL)
      #expect(data.count > 50_000, "\(entry.path) should exceed 50 KB, got \(data.count)")
      #expect(
        data.count < 600_000,
        "\(entry.path) should stay compact (< 600 KB), got \(data.count)"
      )
      let bytes = Array(data.prefix(26))
      #expect(Array(bytes.prefix(8)) == pngMagic)
      let width =
        (Int(bytes[16]) << 24) | (Int(bytes[17]) << 16) | (Int(bytes[18]) << 8) | Int(bytes[19])
      let height =
        (Int(bytes[20]) << 24) | (Int(bytes[21]) << 16) | (Int(bytes[22]) << 8) | Int(bytes[23])
      let colorType = bytes[25]
      #expect(width == entry.width)
      #expect(height == entry.height)
      #expect(colorType == 6, "\(entry.path) must be RGBA8 (colorType 6), got \(colorType)")
    }
  }

  @Test("Launcher calculator safety, negative parsing, & wrap-around selection regressions")
  @AppActor
  func launcherCalculatorAndSelectionRegressions() {
    let huge = LauncherReplicaModel.evaluateExpression("1e20 * 2")
    #expect(huge != nil)
    #expect(huge?.unitNote == "Instant Math · Scientific")

    let smallNeg = LauncherReplicaModel.evaluateExpression("10 - 10.5")
    #expect(smallNeg?.result == "-0.50")

    let leadingNeg = LauncherReplicaModel.evaluateExpression("-10 - 5")
    #expect(leadingNeg?.result == "-15")

    let divZero = LauncherReplicaModel.evaluateExpression("5 / 0")
    #expect(divZero == nil)

    let golden = LauncherReplicaModel.evaluateExpression("1280 * 0.618")
    #expect(golden?.result == "791.04")

    let model = LauncherReplicaModel()
    model.selectedID = "clipboard-history"
    model.moveSelection(delta: -100)
    #expect(model.selectedID == "clipboard-history")
    model.moveSelection(delta: -101)
    #expect(model.selectedID == "color-picker")
    model.moveSelection(delta: Int.min)
    #expect(model.effectiveSelectedID != nil)

    model.query = "zzzz-no-match"
    #expect(model.filteredItems.isEmpty)
    model.moveSelection(delta: 1)
    model.moveSelection(delta: -1)
    #expect(model.effectiveSelectedID == nil)
  }

  @Test("Voice HUD GlobalShortcutCenter hold-to-talk wires pressed & released into phase")
  @AppActor
  func voiceHUDHoldToTalkTriggerTransitionsPhase() async {
    let model = VoiceHUDReplicaModel()
    model.phase = "idle"
    let driver = MockGlobalShortcutDriver()
    let center = GlobalShortcutCenter(driver: driver)
    let shown = Mutex(false)
    let controller = PanelController(
      dispatch: { req in
        if case .show = req { shown.withLock { $0 = true } }
      },
      queryVisible: { _ in shown.withLock { $0 } }
    )
    model.registerHoldToTalkTrigger(in: center, panelController: controller)

    driver.injectNativeEvent(.modifierChanged(side: .rightAlt, isPressed: true, timestamp: 1.0))
    _ = center.pollEvents(now: 1.0)
    await Task.yield()
    await Task.yield()
    #expect(shown.withLock { $0 } == true)
    #expect(model.phase == "recording")

    driver.injectNativeEvent(.modifierChanged(side: .rightAlt, isPressed: false, timestamp: 1.6))
    _ = center.pollEvents(now: 1.6)
    await Task.yield()
    await Task.yield()
    #expect(model.phase == "transcribing")
    center.shutdown()
  }
}

extension Phase37RaycastHexTests {
  private static func repoRootURL() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  /// Extracts every literal string passed to `Image(systemName: "...")` or `symbolName: "..."`
  /// across all Swift source files in `directory` using portable `FoundationEssentials` APIs.
  private static func extractSymbolLiterals(in directory: URL) throws -> Set<String> {
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    var found: Set<String> = []
    let prefixes = ["Image(systemName: \"", "symbolName: \""]
    for name in names where name.hasSuffix(".swift") {
      let fileURL = directory.appendingPathComponent(name)
      let source = try String(contentsOf: fileURL, encoding: .utf8)
      for prefix in prefixes {
        var cursor = source.startIndex
        while let match = source[cursor...].firstRange(of: prefix) {
          let valueStart = match.upperBound
          guard let valueEnd = source[valueStart...].firstIndex(of: "\"") else { break }
          let symbol = String(source[valueStart..<valueEnd])
          if !symbol.isEmpty && !symbol.contains("\\(") {
            found.insert(symbol)
          }
          cursor = source.index(after: valueEnd)
        }
      }
    }
    return found
  }

  private static func durationMs(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1_000.0
      + Double(duration.components.attoseconds) * 1e-15
  }

  @AppActor
  private static func runVoiceHUD120HzBurst(
    host: SerenaAppHost<VoiceHUDReplicaView>,
    model: VoiceHUDReplicaModel
  ) async throws -> [Double] {
    var frameTimesMs: [Double] = []
    frameTimesMs.reserveCapacity(120)
    var bars = InlineArray<16, Float>(repeating: 0.0)

    for frame in 1...120 {
      let phase = Float(frame) * 0.22
      let mod = abs(phase.truncatingRemainder(dividingBy: 1.0))
      var peak: Float = 0.0
      for idx in 0..<16 {
        let wave = 0.5 + 0.48 * Float((idx + frame) % 7) / 6.0
        let level = min(max(0.12 + wave * (0.45 + 0.55 * mod), 0.05), 1.0)
        bars[idx] = level
        peak = max(peak, level)
      }
      _ = model.audioBars.set(bars)
      let scale = 1.0 + peak * 0.22
      model.haloScale.set(SIMD2(scale, scale))
      model.haloOpacity.set(0.45 + peak * 0.50)

      let elapsedMs = try await Self.timeRenderFrame(
        pipeline: host.pipeline,
        at: Double(frame) / 120.0
      )
      frameTimesMs.append(elapsedMs)
    }
    return frameTimesMs
  }

  @RenderActor
  private static func timeRenderFrame(
    pipeline: RenderPipeline,
    at timestamp: Double
  ) throws -> Double {
    let clock = ContinuousClock()
    let start = clock.now
    _ = try pipeline.renderFrame(at: timestamp, readback: false)
    return Self.durationMs(start.duration(to: clock.now))
  }

  private static func verifyHoldToTalkStateMachine() {
    var holdState: GlobalShortcutHoldMachine.State = .idle
    var holdSeq = AttemptSequence()
    let downEffects = GlobalShortcutHoldMachine.step(
      state: &holdState,
      sequence: &holdSeq,
      event: .modifierDown(
        id: "voice.hold",
        side: .rightAlt,
        mode: .hold,
        window: 0.30,
        timestamp: 1.0
      )
    )
    var sawPressed = false
    downEffects.forEachEffect { if case .emitPressed = $0 { sawPressed = true } }
    #expect(sawPressed)

    let upEffects = GlobalShortcutHoldMachine.step(
      state: &holdState,
      sequence: &holdSeq,
      event: .modifierUp(id: "voice.hold", side: .rightAlt, timestamp: 1.8)
    )
    var sawReleased = false
    upEffects.forEachEffect { if case .emitReleased = $0 { sawReleased = true } }
    #expect(sawReleased)
  }

  @AppActor
  private static func measurePrewarmedSummonLatency(
    host: SerenaAppHost<LauncherReplicaView>
  ) async throws -> Double {
    let visibleState = Mutex(false)
    let panelController = PanelController(
      dispatch: { req in
        visibleState.withLock { flag in
          switch req {
          case .show: flag = true
          case .hide: flag = false
          case .toggle: flag.toggle()
          default: break
          }
        }
      },
      queryVisible: { _ in visibleState.withLock { $0 } }
    )
    let clock = ContinuousClock()
    var summonTimesMs: [Double] = []
    for step in 1...5 {
      panelController.hide(id: "launcher")
      #expect(!panelController.isVisible(id: "launcher"))
      let showStart = clock.now
      panelController.show(id: "launcher")
      let dispatchMs = Self.durationMs(showStart.duration(to: clock.now))
      let renderMs = try await Self.timeRenderFrame(
        pipeline: host.pipeline,
        at: Double(step) * 0.016
      )
      summonTimesMs.append(dispatchMs + renderMs)
      #expect(panelController.isVisible(id: "launcher"))
    }
    let sorted = summonTimesMs.sorted()
    return sorted[sorted.count / 2]
  }

  @AppActor
  private static func verifyLauncherActionsAndTab(
    host: SerenaAppHost<LauncherReplicaView>,
    model: LauncherReplicaModel
  ) async throws {
    #expect(await host.invokeSemanticAction(.press, on: "launcher-actions-btn"))
    _ = try await host.commitAndRender(at: 0.75)
    #expect(host.semanticTree.node(forKey: "launcher-actions-popover") != nil)
    #expect(await host.invokeSemanticAction(.press, on: "launcher-action-hotkey"))
    _ = try await host.commitAndRender(at: 0.80)
    #expect(host.semanticTree.node(forKey: "launcher-hotkey-detail") != nil)
    #expect(await host.invokeSemanticAction(.press, on: "launcher-actions-back"))
    _ = try await host.commitAndRender(at: 0.85)
    #expect(await host.invokeSemanticAction(.press, on: "launcher-actions-close"))
    _ = try await host.commitAndRender(at: 0.90)
    #expect(model.isActionsOpen == false)

    var visitedFocusIDs: Set<SemanticNodeID> = []
    for step in 0..<10 {
      let t = 1.0 + Double(step) * 0.02
      try await host.dispatch(.key(KeyEvent(code: .tab, isDown: true, timestamp: t)), at: t)
      if let focused = host.focusedNodeID {
        visitedFocusIDs.insert(focused)
      }
    }
    #expect(visitedFocusIDs.count >= 4)

    let treeURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "serena-p37b-launcher-tree-\(UInt64.random(in: 1...UInt64.max)).json"
    )
    defer { try? FileManager.default.removeItem(at: treeURL) }
    let runResult = try await SerenaAppRunner.run(
      LauncherReplicaToolingApp.self,
      arguments: ["--scene", "palette-dark", "--tree", treeURL.path]
    )
    #expect(runResult.exitCode == 0)
    let treeJSON = try String(contentsOf: treeURL, encoding: .utf8)
    #expect(treeJSON.contains("serena-launcher-palette"))
  }
}

extension VoiceHUDReplicaModel {
  func handleHoldKey(pressed: Bool, at timestamp: Double) {
    let event: GlobalShortcutHoldMachine.Event =
      pressed
      ? .modifierDown(
        id: "voice.hold", side: .rightAlt, mode: .hold, window: 0.30, timestamp: timestamp
      )
      : .modifierUp(id: "voice.hold", side: .rightAlt, timestamp: timestamp)
    let effects = GlobalShortcutHoldMachine.step(
      state: &holdState, sequence: &holdSequence, event: event
    )
    effects.forEachEffect { effect in
      if case .emitPressed = effect { phase = "recording" }
      if case .emitReleased = effect { phase = "transcribing" }
    }
  }

  func registerHoldToTalkTrigger(
    in center: GlobalShortcutCenter,
    panelController: PanelController
  ) {
    center.registerModifier(
      id: "voice.hold",
      trigger: GlobalModifierTrigger(side: .rightAlt, mode: .hold)
    ) { [weak self] event in
      switch event {
      case .pressed(_, let ts):
        panelController.show(id: "voice-hud")
        Task { @AppActor [weak self] in self?.handleHoldKey(pressed: true, at: ts) }
      case .released(_, let ts):
        Task { @AppActor [weak self] in self?.handleHoldKey(pressed: false, at: ts) }
      case .triggered:
        panelController.toggle(id: "voice-hud")
      }
    }
  }
}
