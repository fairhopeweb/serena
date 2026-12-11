import SerenaA11y
import SerenaCore
import SerenaHost
import SerenaRender
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaDesktop
@testable import SerenaUI

private enum DesktopHookTestError: Error, Equatable {
  case beforeStartFailed
  case primaryReadyFailed
}

@Suite("DesktopLoopHooks & Single-Window Runner", .serialized)
struct DesktopLoopHooksTests {
  @Test("DesktopAppLauncher.runSingleWindow applies DesktopLoopHooks in strict lifecycle order")
  func runSingleWindowLifecycleHooksAndOverrides() async throws {
    let order = Mutex<[String]>([])
    let observedConfig = Mutex<WindowConfig?>(nil)
    let observedTheme = Mutex<Theme?>(nil)
    let observedReducedMotion = Mutex<Bool?>(nil)
    let applyEnvCalls = Mutex(0)
    let controller = DesktopAppController()

    let hooks = DesktopLoopHooks(
      initialTitle: "Hooked Studio",
      initialSize: (width: 640, height: 360),
      initialScale: 2.0,
      initialTheme: .dark,
      initialReducedMotion: true,
      initialPresentMode: .mailbox,
      traceLaunch: "hook-test",
      traceHz: 60.0,
      applyEnvironment: { _ in
        applyEnvCalls.withLock { $0 += 1 }
      },
      onBeforeEventLoopStart: { handles, _ in
        order.withLock { $0.append("beforeStart:\(handles.count)") }
      },
      onPrimaryHostReady: { appHost, ctrl in
        order.withLock { $0.append("primaryReady") }
        let theme = appHost.environment.theme
        let reduced = appHost.environment.reducedMotion
        observedTheme.withLock { $0 = theme }
        observedReducedMotion.withLock { $0 = reduced }
        ctrl.requestStop()
      },
      onAfterEventLoopExit: {
        order.withLock { $0.append("afterExit") }
      }
    )

    let stats = try await runOffCooperativePool(name: "test.desktop.hooks") {
      try DesktopAppLauncher.runSingleWindow(
        title: "Original",
        width: 320,
        height: 200,
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          visible: false,
          enableAccessibility: false
        ),
        hooks: hooks,
        controller: controller,
        windowFactory: { cfg in
          observedConfig.withLock { $0 = cfg }
          return MockDesktopWindowHost(config: cfg)
        },
        makeRoot: {
          Text("Hooked").id("hook.label")
        }
      )
    }

    #expect(stats.windowsOpened == 1)
    #expect(stats.framesPresented >= 1)
    #expect(order.withLock { $0 } == ["beforeStart:1", "primaryReady", "afterExit"])
    let cfg = try #require(observedConfig.withLock { $0 })
    #expect(cfg.title == "Hooked Studio")
    #expect(cfg.width == 640)
    #expect(cfg.height == 360)
    #expect(cfg.scaleFactor == 2.0)
    #expect(observedTheme.withLock { $0 } == .dark)
    #expect(observedReducedMotion.withLock { $0 } == true)
    // Invoked once for previewEnv and once for applySceneEnvironment (not duplicated via descriptor).
    #expect(applyEnvCalls.withLock { $0 } == 2)
  }

  @Test("DesktopAppLauncher.run registers SerenaGPUBackend as the default pipeline backend")
  func desktopLauncherRegistersGPUBackend() async throws {
    RenderBackendRegistry.reset()
    #expect(!RenderBackendRegistry.hasRegisteredFactory)

    let stats = try await runOffCooperativePool(name: "test.desktop.registergpu") {
      try DesktopAppLauncher.runSingleWindow(
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false,
          visible: false,
          enableAccessibility: false,
          maxFrames: 1
        ),
        windowFactory: { MockDesktopWindowHost(config: $0) },
        makeRoot: { Text("GPU Registered") }
      )
    }

    #expect(stats.framesPresented == 1)
    #expect(RenderBackendRegistry.hasRegisteredFactory)
  }

  @Test("Throwing onBeforeEventLoopStart still runs onAfterEventLoopExit and tears down cleanly")
  func throwingBeforeEventLoopStartRunsTeardownAndPropagates() async {
    let order = Mutex<[String]>([])
    let mockBox = Mutex<MockDesktopWindowHost?>(nil)
    let a11yDriver = AccessKitLiveDriver()

    let hooks = DesktopLoopHooks(
      onBeforeEventLoopStart: { _, _ in
        order.withLock { $0.append("beforeStart") }
        throw DesktopHookTestError.beforeStartFailed
      },
      onPrimaryHostReady: { _, _ in
        order.withLock { $0.append("primaryReady") }
      },
      onAfterEventLoopExit: {
        order.withLock { $0.append("afterExit") }
      }
    )

    do {
      _ = try await runOffCooperativePool(name: "test.desktop.beforestart.throw") {
        try DesktopAppLauncher.runSingleWindow(
          options: DesktopLaunchOptions(
            preferNativeWebGPU: false,
            visible: false,
            enableAccessibility: true
          ),
          hooks: hooks,
          windowFactory: { cfg in
            let mock = MockDesktopWindowHost(config: cfg)
            mockBox.withLock { $0 = mock }
            return mock
          },
          accessKitDriverFactory: { a11yDriver },
          makeRoot: { Text("BeforeStart Throw") }
        )
      }
      Issue.record("Expected DesktopHookTestError.beforeStartFailed to propagate")
    } catch let error as DesktopHookTestError {
      #expect(error == .beforeStartFailed)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }

    #expect(order.withLock { $0 } == ["beforeStart", "afterExit"])
    #expect(mockBox.withLock { $0 }?.closeCount == 1)
    #expect(!a11yDriver.isAttachedToNativeAdapter)
    #expect(!a11yDriver.hasActionCallback)
    a11yDriver.close()
  }

  @Test("Throwing onPrimaryHostReady still runs onAfterEventLoopExit and tears down cleanly")
  func throwingPrimaryHostReadyRunsTeardownAndPropagates() async {
    let order = Mutex<[String]>([])
    let mockBox = Mutex<MockDesktopWindowHost?>(nil)
    let a11yDriver = AccessKitLiveDriver()

    let hooks = DesktopLoopHooks(
      onBeforeEventLoopStart: { _, _ in
        order.withLock { $0.append("beforeStart") }
      },
      onPrimaryHostReady: { _, _ in
        order.withLock { $0.append("primaryReady") }
        throw DesktopHookTestError.primaryReadyFailed
      },
      onAfterEventLoopExit: {
        order.withLock { $0.append("afterExit") }
      }
    )

    do {
      _ = try await runOffCooperativePool(name: "test.desktop.primaryready.throw") {
        try DesktopAppLauncher.runSingleWindow(
          options: DesktopLaunchOptions(
            preferNativeWebGPU: false,
            visible: false,
            enableAccessibility: true
          ),
          hooks: hooks,
          windowFactory: { cfg in
            let mock = MockDesktopWindowHost(config: cfg)
            mockBox.withLock { $0 = mock }
            return mock
          },
          accessKitDriverFactory: { a11yDriver },
          makeRoot: { Text("PrimaryReady Throw") }
        )
      }
      Issue.record("Expected DesktopHookTestError.primaryReadyFailed to propagate")
    } catch let error as DesktopHookTestError {
      #expect(error == .primaryReadyFailed)
    } catch {
      Issue.record("Unexpected error: \(error)")
    }

    #expect(order.withLock { $0 } == ["beforeStart", "primaryReady", "afterExit"])
    #expect(mockBox.withLock { $0 }?.closeCount == 1)
    #expect(!a11yDriver.isAttachedToNativeAdapter)
    #expect(!a11yDriver.hasActionCallback)
    a11yDriver.close()
  }
}
