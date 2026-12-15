import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

@Suite("Native backdrop coordination")
@AppActor
struct DesktopBackdropTests {
  private func makeState(
    _ material: BehindWindowMaterial, host: MockDesktopWindowHost
  ) async -> DesktopWindowAppState {
    let descriptor = AppSceneCatalog.resolve(
      scene: Window("Test") { EmptyView() }.behindWindowMaterial(material)
    ).windows[0]
    let (state, _) = await DesktopWindowLoop.startWindowAppState(
      descriptor: descriptor, width: 100, height: 100, safeAreaInsets: .zero,
      scale: 1, preferNativeWebGPU: false, clipboard: host.clipboard, wake: host.wakeHandle,
      openWindowAction: .default, appChannel: DesktopAppWorkChannel(),
      renderChannel: DesktopRenderSignalChannel())
    state.backdrop.install(on: host)
    _ = state.queryReadiness()
    return state
  }

  @Test
  func sceneOverridesSurviveLiveSystemPreferences() async throws {
    let host = MockDesktopWindowHost(config: WindowConfig())
    host.installMaterial.withLock { handler in handler = { _ in true } }
    let descriptor = AppSceneCatalog.resolve(
      scene: Window("Test") { EmptyView() }
        .behindWindowMaterial(.glass(tint: .red))
        .environment(\.reduceTransparency, true)
        .environment(\.increaseContrast, true)
        .environment(\.reducedMotion, false)
        .environment(\.voiceOverEnabled, true)
        .themeResolver { _, contrast in contrast ? .dark : .light }
    ).windows[0]
    let (state, _) = await DesktopWindowLoop.startWindowAppState(
      descriptor: descriptor, width: 100, height: 100, safeAreaInsets: .zero,
      scale: 1, preferNativeWebGPU: false, clipboard: host.clipboard, wake: host.wakeHandle,
      openWindowAction: .default, appChannel: DesktopAppWorkChannel(),
      renderChannel: DesktopRenderSignalChannel())
    state.backdrop.install(on: host)
    let app = state.appHost
    #expect(state.backdrop.consume(on: app))
    #expect(app.environment.theme == .dark)
    #expect(!app.isTransparent && app.session.clearColor == .red)
    try await app.dispatch(.accessibilityDisplayChange(.init(systemAccentColor: .green)))
    #expect(app.environment.systemAccentColor == .green)
    #expect(app.environment.reduceTransparency && app.environment.increaseContrast)
    #expect(app.environment.theme == .dark && app.environment.voiceOverEnabled)
    #expect(state.backdrop.consume(on: app))
    #expect(!app.isTransparent && app.session.clearColor == .red)
    try await app.dispatch(.accessibilityDisplayChange(.init(reducedMotion: true)))
    #expect(!app.environment.reducedMotion)
    await state.clearWakeAndDetachSurface()
  }

  @Test
  func reentrantReversalDuringInstallation() async {
    let host = MockDesktopWindowHost(config: WindowConfig())
    let calls = Mutex<[BehindWindowMaterial]>([])
    host.installMaterial.withLock { handler in
      handler = { material in
        calls.withLock { $0.append(material) }
        return true
      }
    }
    let state = await makeState(.hudWindow, host: host)
    let backdrop = state.backdrop
    let channel = state.appHost.environment.setBehindWindowMaterial
    host.installMaterial.withLock { handler in
      handler = { [weak host] material in
        calls.withLock { $0.append(material) }
        if material == .none {
          channel(.hudWindow)
          if let host { backdrop.applyPending(on: host) }
        }
        return true
      }
    }
    channel(.none)
    backdrop.applyPending(on: host)
    #expect(calls.withLock { $0 } == [.hudWindow, .none, .hudWindow])
    #expect(backdrop.consume(on: state.appHost))
    #expect(state.appHost.isTransparent)
    #expect(state.appHost.session.clearColor == .clear)
    await state.clearWakeAndDetachSurface()
  }

  @Test
  func unsupportedAtLaunchAndLiveChanges() async {
    let host = MockDesktopWindowHost(config: WindowConfig(), videoDriverName: "wayland")
    let state = await makeState(.glass(tint: .red), host: host)
    let app = state.appHost
    #expect(!state.backdrop.initialTransparency)
    #expect(!app.isTransparent && app.session.clearColor == .red)
    let update = app.environment.setBehindWindowMaterial
    update(.glass(tint: .blue))
    state.backdrop.applyPending(on: host)
    #expect(state.backdrop.consume(on: app))
    #expect(!app.isTransparent && app.session.clearColor == .blue)
    let commit = app.buildSceneCommit(at: 0)
    #expect(commit.surfaceTransparent == false && commit.clearColor == .blue)
    update(.none)
    state.backdrop.applyPending(on: host)
    #expect(state.backdrop.consume(on: app))
    #expect(!app.isTransparent && app.session.clearColor == app.environment.theme.palette.canvas)
    await state.clearWakeAndDetachSurface()
  }

  @Test
  func failureAfterSuccessfulGlassAndRecovery() async throws {
    let host = MockDesktopWindowHost(config: WindowConfig())
    host.installMaterial.withLock { handler in handler = { $0 != .glass(tint: .orange) } }
    let state = await makeState(.hudWindow, host: host)
    let app = state.appHost
    #expect(state.backdrop.initialTransparency && app.isTransparent)
    app.environment.setBehindWindowMaterial(.glass(tint: .orange))
    state.backdrop.applyPending(on: host)
    #expect(state.backdrop.consume(on: app))
    #expect(!app.isTransparent && app.session.clearColor == .orange)
    app.environment.setBehindWindowMaterial(.glass(tint: .green))
    state.backdrop.applyPending(on: host)
    #expect(state.backdrop.consume(on: app))
    #expect(app.isTransparent && app.session.clearColor == .clear)
    try await app.dispatch(.accessibilityDisplayChange(.init(reduceTransparency: true)))
    state.backdrop.applyPending(on: host)
    #expect(state.backdrop.consume(on: app))
    #expect(!app.isTransparent && app.session.clearColor == .green)
    try await app.dispatch(.accessibilityDisplayChange(.init()))
    state.backdrop.applyPending(on: host)
    #expect(state.backdrop.consume(on: app))
    #expect(app.isTransparent && app.session.clearColor == .clear)
    await state.clearWakeAndDetachSurface()
  }
}
