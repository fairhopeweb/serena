import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaDesktop

enum WindowAction: Sendable, Equatable {
  case parent(String?)
  case alpha(Float, animated: Bool)
  case frame(LayoutRect, animated: Bool)
  case endEditing
}

extension MockDesktopWindowHost {
  func setParentWindow(_ parent: (any LiveWindowHost)?) {
    let title = parent?.windowState.title
    windowActions.withLock { $0.append(.parent(title)) }
  }

  func setOverlayAlpha(_ alpha: Float, animated: Bool) {
    windowActions.withLock { $0.append(.alpha(alpha, animated: animated)) }
  }

  func setFrame(_ frame: LayoutRect, animated: Bool) {
    windowActions.withLock { $0.append(.frame(frame, animated: animated)) }
  }

  func endEditing() { windowActions.withLock { $0.append(.endEditing) } }
}

private final class PanelActivity: Sendable {
  let resignations = Mutex(0)
  let started = Mutex(false)
  let cancelled = Mutex(false)
}

private struct Workspace: App {
  let activity: PanelActivity
  init() { activity = PanelActivity() }
  init(activity: PanelActivity) { self.activity = activity }

  var body: some Scene {
    OverlayPanel("Tip", id: "tip", width: 180, height: 130, initiallyVisible: true) {
      Text("Tip")
    }
    .attachToParentWindow(id: "main")
    .onResignKey { activity.resignations.withLock { $0 += 1 } }
    Window("Main", id: "main", width: 240, height: 160) { Text("Owner") }
      .windowTitlebarSeparator(.none)
      .windowTrafficLightOffset(SIMD2(18, 14))
    OverlayPanel(
      "Particles", id: "particles", width: 180, height: 130,
      overlaySpec: OverlaySpec(
        passThroughPointer: true, hasShadow: false, constrainToScreen: false),
      initiallyVisible: true, ownerWindowID: "main"
    ) {
      Text("Particles").task {
        activity.started.withLock { $0 = true }
        do {
          try await Task.sleep(for: .seconds(20))
        } catch {
          activity.cancelled.withLock { $0 = Task.isCancelled }
        }
      }
    }
    Window("Sibling", id: "sibling", width: 180, height: 130) { Text("Sibling") }
    OverlayPanel("Delayed", id: "delayed", width: 180, height: 130, ownerWindowID: "main") {
      Text("Delayed")
    }
    .windowAutoOpen(false)
  }
}

@Suite("Desktop window controls and owned overlays")
struct WindowControllerTests {
  private static var options: DesktopLaunchOptions {
    DesktopLaunchOptions(
      preferNativeWebGPU: false, enableAccessibility: false, maxDurationSeconds: 6,
      useMockLaunchContext: true)
  }

  @Test @AppActor
  func sceneOverrides() throws {
    func requireValue<T: BitwiseCopyable & Sendable & Hashable>(_ value: T) -> T { value }
    var spec = requireValue(OverlaySpec(alpha: .nan))
    #expect(spec.hasShadow && spec.constrainToScreen && spec.alpha == 1)
    #expect(spec.collectionBehavior == [.fullScreenAuxiliary, .stationary, .canJoinAllSpaces])
    spec.alpha = -2
    #expect(spec.alpha == 0)
    spec.alpha = 4
    #expect(spec.alpha == 1)
    let activity = PanelActivity()
    let catalog = AppSceneCatalog.resolve(Workspace(activity: activity))
    let descriptors = DesktopWindowLoop.applyHookOverrides(
      .init(initialTitle: "Tip Override"),
      to: catalog.windows.map { $0.applying(.init(colorScheme: .dark)) })
    let tip = descriptors[0]
    #expect(tip.ownership == .child(parentWindowID: "main"))
    tip.onResignKey?()
    #expect(activity.resignations.withLock { $0 } == 1)
    let config = descriptors[1].makeWindowConfig()
    #expect(config.chrome.trafficLightOffset == SIMD2(18, 14))
    #expect(config.chrome.separator == .none)
    #expect(descriptors[2].ownership == .independent(ownerWindowID: "main"))
    let particles = try #require(descriptors[2].overlaySpec)
    #expect(!particles.hasShadow && !particles.constrainToScreen && particles.passThroughPointer)
  }

  @Test @AppActor
  func geometryAndCommands() {
    let geometry = Mutex(
      WindowGeometry(
        frame: LayoutRect(x: -750, y: -130, width: 640, height: 460),
        isKeyWindow: true, hasAttachedSheet: true))
    geometry.withLock {
      $0.contentOrigin = SIMD2(-750, -110)
      $0.screenVisibleFrame = LayoutRect(x: -820, y: -100, width: 820, height: 640)
      $0.pointerScreenFrame = LayoutRect(x: 0, y: 0, width: 1200, height: 900)
      $0.pointerScreenVisibleFrame = LayoutRect(x: 0, y: 34, width: 1200, height: 810)
      $0.desktopFrame = LayoutRect(x: -820, y: -100, width: 2020, height: 1000)
    }
    let requests = Mutex<[WindowControlRequest]>([])
    let controller = WindowController(
      read: { geometry.withLock { $0 } },
      dispatch: { request in requests.withLock { $0.append(request) } })
    #expect(controller.isKeyWindow && controller.hasAttachedSheet)
    #expect(controller.convertToScreen(SIMD2(10, 10)) == SIMD2(-740, -100))
    #expect(controller.convertToScreen(LayoutRect(width: 24)).origin == SIMD2(-750, -110))
    #expect(controller.pointerScreenVisibleFrame.y == 34)
    #expect(controller.pointerScreenFrame.y == 0)
    #expect(controller.desktopFrame.width == 2020)
    controller.openSidebarGrowingWindow(by: 250)
    controller.openSidebarGrowingWindow(by: .nan)
    geometry.withLock { $0.isFullScreen = true }
    controller.openSidebarGrowingWindow(by: 100)
    controller.setFrame(LayoutRect(x: .infinity, width: 20, height: 20))
    controller.bringToFront(unhide: false, deminiaturize: true)
    controller.toggleFullScreen()
    controller.endEditing()
    controller.close()
    let clamped = LayoutRect(x: -820, y: -100, width: 820, height: 460)
    let expected: [WindowControlRequest] = [
      .setFrame(clamped, animated: true), .bringToFront(unhide: false, deminiaturize: true),
      .toggleFullScreen, .endEditing, .close,
    ]
    #expect(requests.withLock { $0 } == expected)
  }

  @Test("Panel tasks, focus and native attachments follow the owner", arguments: [false, true])
  func panelLifetime(quit: Bool) async throws {
    let activity = PanelActivity()
    let controller = DesktopAppController()
    let shared = SharedMockQueueWake()
    let hosts = Mutex<[String: MockDesktopWindowHost]>([:])
    let stats = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { Workspace(activity: activity) }, options: Self.options, controller: controller,
        windowFactory: { config in
          let host = MockDesktopWindowHost(config: config, sharedWake: shared)
          hosts.withLock { $0[config.title] = host }
          return host
        },
        onWindowsReady: { handles in
          let tip = try #require(hosts.withLock { $0["Tip"] })
          let main = try #require(hosts.withLock { $0["Main"] })
          let independent = try #require(hosts.withLock { $0["Particles"] })
          let sibling = try #require(hosts.withLock { $0["Sibling"] })
          let env = await handles[1].appHost.environment
          let window = env.windowController
          #expect(window.frame.size == SIMD2(240, 160))
          #expect(tip.windowActions.withLock { $0 } == [.parent("Main")])
          tip.enqueueSynthetic(.focusChange(true))
          tip.enqueueSynthetic(.focusChange(false))
          tip.enqueueSynthetic(.focusChange(false))
          let frame = LayoutRect(x: 4, y: 12, width: 400, height: 150)
          window.setFrame(frame, animated: true)
          await window.endEditing()
          env.panelController.setAlpha(0.5, for: "tip", animated: true)
          try #require(
            await waitUntilDesktopCondition(timeoutMilliseconds: 2000) {
              activity.resignations.withLock { $0 } == 1 && activity.started.withLock { $0 }
                && main.windowActions.withLock { $0.last == .endEditing }
                && tip.windowActions.withLock { $0.last == .alpha(0.5, animated: true) }
            })
          #expect(main.windowActions.withLock { $0.first } == .frame(frame, animated: true))
          if !quit {
            window.close()
            try #require(
              await waitUntilDesktopCondition(timeoutMilliseconds: 2000) {
                !main.windowState.isOpen && !independent.windowState.isOpen
                  && !tip.windowState.isOpen && activity.cancelled.withLock { $0 }
              })
            #expect(window.frame == .zero)
            #expect(sibling.windowState.isOpen)
            env.panelController.show(id: "delayed")
            window.bringToFront()
            #expect(main.raiseCount == 0)
          }
          controller.requestStop()
        })
    }
    #expect(stats.windowsOpened == 4)
    let tip = try #require(hosts.withLock { $0["Tip"] })
    #expect(tip.windowActions.withLock { $0.last } == .parent(nil))
    let particles = try #require(hosts.withLock { $0["Particles"] })
    #expect(particles.windowActions.withLock { $0.isEmpty })
    #expect(activity.cancelled.withLock { $0 })
    #expect(activity.resignations.withLock { $0 } == 1)
    #expect(hosts.withLock { $0.values.allSatisfy { $0.closeCount == 1 } })
  }

  @Test("An owner closing during panel bootstrap cancels the pending reveal")
  func cancelledBootstrap() async throws {
    let cancelled = Mutex(false)
    let controller = DesktopAppController()
    let hooks = DesktopLoopHooks(onWindowBootstrap: { handle in
      guard handle.windowID == "delayed" else { return }
      controller.requestClose(windowID: "main")
      defer { cancelled.withLock { $0 = Task.isCancelled } }
      try await Task.sleep(for: .seconds(3))
      Issue.record("An ownerless panel finished opening")
    })
    let stats = try await runOffCooperativePool {
      try DesktopAppLauncher.run(
        makeApp: { Workspace() }, options: Self.options, hooks: hooks, controller: controller,
        windowFactory: { MockDesktopWindowHost(config: $0) },
        onWindowsReady: { handles in
          await handles[1].appHost.environment.panelController.show(id: "delayed")
          try #require(
            await waitUntilDesktopCondition(timeoutMilliseconds: 2000) {
              cancelled.withLock { $0 }
            })
          controller.requestStop()
        })
    }
    #expect(stats.windowsOpened == 5)
    #expect(cancelled.withLock { $0 })
  }
}
