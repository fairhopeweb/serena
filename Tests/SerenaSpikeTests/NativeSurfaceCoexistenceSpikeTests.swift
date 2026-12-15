import SerenaCore
import SerenaGPU
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

#if os(macOS)
  import AppKit
  import SerenaHost

  @testable import SerenaMacWindow
#endif

private final class ChildDriver: NativeSurfaceDriver {
  let backendName = "spike"
  let isAvailable = true
  let mounted = Mutex<NativeSurfaceContext?>(nil)
  let actions = Mutex<[String]>([])
  let lifecycle = Mutex<[String]>([])
  let placementHook = Mutex<(@Sendable () -> Void)?>(nil)
  #if os(macOS)
    @MainActor var view: ChildView?

    @MainActor
    func attach(to window: NativeSurfaceHandle?) {
      guard let window,
        let content = MacThread0Trampoline.checkedNSWindow(from: window)?.contentView
      else { return }
      let child = ChildView(frame: content.bounds)
      content.addSubview(child)
      view = child
    }
  #endif

  func createSurface(
    parentWindow _: NativeSurfaceHandle?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    .init(rawValue: 1)
  }

  func setFocused(_ focused: Bool, for _: EmbeddedSurfaceHandle) {
    actions.withLock { $0.append(focused ? "focus" : "resign") }
    #if os(macOS)
      _ = MacThread0Trampoline.runIfMainThread {
        guard let view, let window = unsafe view.window else { return }
        if focused {
          window.makeFirstResponder(view)
        } else if window.firstResponder === view {
          window.makeFirstResponder(window.contentView)
        }
      }
    #endif
  }

  func updatePlacement(_ placement: NativeSurfacePlacement, for _: EmbeddedSurfaceHandle) {
    placementHook.withLock { $0 }?()
    #if os(macOS)
      _ = MacThread0Trampoline.runIfMainThread {
        guard let view, let parent = unsafe view.superview else { return }
        let rect = placement.clipRect
        let y =
          parent.isFlipped ? CGFloat(rect.y) : parent.bounds.height - CGFloat(rect.y + rect.height)
        view.frame = NSRect(
          x: CGFloat(rect.x), y: y, width: CGFloat(rect.width),
          height: CGFloat(rect.height))
        view.isHidden = !placement.isEffectivelyVisible
      }
    #endif
  }

  func captureSnapshot(
    for _: EmbeddedSurfaceHandle, maxWidth _: Int, maxHeight _: Int
  ) async -> NativeSurfaceSnapshot? {
    Issue.record("Floating chrome must not ask the child for a bitmap")
    return nil
  }

  func destroySurface(_ handle: EmbeddedSurfaceHandle) {
    lifecycle.withLock { $0.append("destroy") }
    mounted.withLock { $0 = nil }
    #if os(macOS)
      MacThread0Trampoline.performOnMainThread { [self] in
        view?.removeFromSuperview()
        view = nil
      }
    #endif
  }
}

private struct TestSurface: NativeSurfaceRepresentable {
  let driver: ChildDriver
  var fail = false
  var scrollPassthroughPolicy: NativeSurfaceScrollPassthroughPolicy { .atEdges(axes: .vertical) }

  func surfaceDriver(in _: EnvironmentValues) -> any NativeSurfaceDriver { driver }

  func makeSurface(
    context: NativeSurfaceContext
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    driver.lifecycle.withLock { $0.append("make") }
    driver.mounted.withLock { $0 = context }
    if fail {
      context.enqueueMainThread { [token = ReentrantToken(context)] in _ = token }
    }
    let parent = context.parentWindow
    context.enqueueMainThread {
      driver.actions.withLock { $0.append("create") }
      #if os(macOS)
        if let parent { MainActor.assumeIsolated { driver.attach(to: parent) } }
      #else
        _ = parent
      #endif
    }
    if fail { throw .creationFailed("intentional failure") }
    return try driver.createSurface(parentWindow: parent)
  }

  func updateSurface(_: EmbeddedSurfaceHandle, context _: NativeSurfaceContext) {}
}

@Suite("In-window native surface coexistence", .serialized)
struct NativeSurfaceCoexistenceSpikeTests {
  @Test("Mount fences reject work after unmount, failed creation, handle reuse or shutdown")
  @AppActor
  func mountLifetime() async throws {
    let first = ChildDriver()
    let second = ChildDriver()
    let reconciler = NativeSurfaceReconciler()
    let host = await SerenaAppHost.start(root: TestSurface(driver: first))
    host.attachNativeSurfaceReconciler(reconciler, parentWindow: nil)
    _ = await host.commit()
    let stale = try #require(first.mounted.withLock { $0 })
    #expect(stale.scrollPassthroughPolicy == .atEdges(axes: .vertical))
    #expect(host.nativeSurfacePlacements.first?.passesVerticalEdges == true)
    stale.requestFocus()
    host.root = TestSurface(driver: second)
    _ = await host.commit()
    let live = try #require(second.mounted.withLock { $0 })
    live.requestFocus()
    live.resignFocus()
    reconciler.reconcile(host.nativeSurfacePlacements)
    #expect(first.actions.withLock { $0 }.isEmpty)
    #expect(second.actions.withLock { $0 } == ["create", "focus", "resign"])
    #expect(!host.needsCommit)
    stale.wakeApp()
    #expect(!host.needsCommit)
    live.wakeApp()
    #expect(host.needsCommit)
    live.requestFocus()
    host.root = TestSurface(driver: first, fail: true)
    _ = await host.commit()
    reconciler.drainPendingCommands()
    #expect(first.actions.withLock { $0 }.isEmpty)
    #expect(second.actions.withLock { $0 }.count == 3)
    #expect(reconciler.activeSurfaceCount == 0)
    first.mounted.withLock { $0 = nil }
    host.teardownNativeSurfaces()
    live.requestFocus()
    #expect(!reconciler.hasPendingCommands)
  }

  @Test("Ownership is stable from mayBegin through momentum, with axis-selective edge handoff")
  func scrollOwnership() {
    var machine = StateMachineRunner<NativeScrollLatch>(initialState: .init())
    func route(
      _ phase: MacScrollPhase, _ momentum: MacScrollMomentumPhase = .none,
      hit: NativeScrollLatch.Owner = .parent, dx: Float = 0, dy: Float = 0
    ) -> NativeScrollLatch.Owner {
      var sample = MacScrollSample()
      sample.phase = phase.rawValue
      sample.momentumPhase = momentum.rawValue
      sample.deltaX = dx
      sample.deltaY = dy
      var owner = hit
      machine.send(.init(sample: sample, hit: hit)) { owner = $0 }
      return owner
    }
    #expect(route(.mayBegin, hit: .child) == .child)
    #expect(route(.began, dy: 10) == .child)
    #expect(route(.changed, dy: 14) == .child)
    #expect(route(.ended) == .child)
    #expect(route(.none, .began) == .child)
    #expect(route(.none, .changed, dy: 4) == .child)
    #expect(route(.none, .ended) == .child)
    #expect(route(.began, hit: .undecided(.bottom), dy: 3) == .parent)
    #expect(route(.changed, hit: .child, dx: 9) == .parent)
    #expect(route(.cancelled) == .parent)
    #expect(route(.mayBegin, hit: .undecided(.bottom)) == .undecided(.bottom))
    #expect(route(.began, dx: 6, dy: 2) == .child)
    #expect(route(.none, hit: .undecided(.top), dy: 8) == .child)
    #expect(route(.none, hit: .undecided(.top), dy: -8) == .parent)
  }
}

#if os(macOS)
  @MainActor
  private final class ChildView: NSTextView {
    var marked = false
    var keys = 0

    override func hasMarkedText() -> Bool { marked }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
      _ = unsafe window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) { keys += 1 }
  }

  extension NativeSurfaceCoexistenceSpikeTests {
    @AppActor
    private func makeApp(
      driver: ChildDriver, parent: NativeSurfaceHandle, reconciler: NativeSurfaceReconciler
    ) async -> SerenaAppHost<AnyView> {
      let root = ZStack {
        TestSurface(driver: driver).frame(width: 320, height: 240)
        VStack(spacing: 8) {
          TextEditor(controller: TextFieldController()).id("editor").frame(width: 240, height: 80)
            .nativeSurfaceOverlayChrome()
          VStack {
            Button("Open") { driver.actions.withLock { $0.append("click") } }
              .frame(width: 100, height: 38).glassEffect().frame(width: 104, height: 42)
              .nativeSurfaceOverlayChrome()
          }.frame(width: 104, height: 42).scaleEffect(0.5).opacity(0.5)
        }.frame(width: 240, height: 130)
      }.frame(width: 320, height: 240)
        .onWindowKeyDown(priority: .intercept, shortcuts: [.init("k")]) { key in
          driver.actions.withLock { $0.append(key.code == .k ? "shortcut" : "unexpected") }
          return true
        }
      SerenaGPUBackend.registerAsDefaultPipelineBackend()
      let app = await SerenaAppHost.start(
        root: AnyView(root), width: 320, height: 240, reducedMotion: true, preferNativeWebGPU: true
      )
      app.attachNativeSurfaceReconciler(reconciler, parentWindow: parent)
      return app
    }

    @MainActor
    @Test("Cocoa routes focus, marked text, a reserved chord and live glass in one SDL window")
    func liveWindow() async throws {
      let host = try SDL3WindowHost(
        config: WindowConfig(width: 320, height: 240), visible: true, videoDriverOverride: "cocoa"
      )
      defer { host.close() }
      let parent = try #require(host.nativeWindowHandle)
      let window = try #require(MacThread0Trampoline.checkedNSWindow(from: parent))
      let content = try #require(window.contentView)
      let monitor = try #require(host.nativeSurfaceMonitor)
      let reconciler = NativeSurfaceReconciler(monitor: monitor)
      let driver = ChildDriver()
      let app = await makeApp(driver: driver, parent: parent, reconciler: reconciler)
      guard await app.isUsingHardwareGPU else {
        if GPUTestEnvironment.requiresGPU { Issue.record("Missing Metal adapter") }
        return
      }
      let layer = try #require(reconciler.frontChromeLayer)
      let pipeline = await app.pipeline
      await pipeline.attachFrontChrome(layer: layer) { monitor.presentChrome($0) }
      try await app.attachWindowSurface(host.extractNativeSurface(), width: 320, height: 240)
      _ = await app.commit()
      reconciler.reconcile(await app.nativeSurfacePlacements)
      let child = try #require(driver.view)
      #expect(!child.isHidden)
      try #require(await app.invokeSemanticAction(.focus, on: "editor"))
      #expect(await app.activeTextInputSession.isActive)
      let outcome = try await app.presentCurrentFrame(at: 1)
      #expect(outcome.status == .presented || outcome.status == .suboptimalPresented)
      try await Task.sleep(for: .milliseconds(40))
      let overlay = try #require(content.subviews.last as? FrontChromeOverlay)
      let (inside, outside) = try assertScaledGlass(overlay, content, child)
      try scrollHitTest(overlay, outside, inside, window, await app.nativeSurfacePlacements)
      #expect(unsafe child.window === window)
      #expect(unsafe overlay.window === window)
      _ = host.pollEvents()
      host.startTextInput()
      let entering = try NativeSurfaceInputSpike.enteringChild(host) {
        NSApp.sendEvent(try mouse(.leftMouseDown, at: outside, overlay, window))
        NSApp.sendEvent(try mouse(.leftMouseUp, at: outside, overlay, window))
      }
      #expect(window.firstResponder === child)
      for event in entering { try await app.dispatch(event) }
      #expect(monitor.hasFocusedChild)
      #expect(await app.focusedNodeID == nil)
      #expect(await !app.activeTextInputSession.isActive)
      host.stopTextInput()
      #expect(window.firstResponder === child)
      try await shortcuts(child, window, host, app, driver)
      let editor = try #require(await app.layoutRect(forKey: "editor"))
      let address = NSPoint(x: CGFloat(editor.x + 10), y: CGFloat(editor.y + 10))
      let leaving = try NativeSurfaceInputSpike.leavingChild(host) {
        NSApp.sendEvent(try mouse(.leftMouseDown, at: address, overlay, window))
        NSApp.sendEvent(try mouse(.leftMouseUp, at: address, overlay, window))
      }
      for event in leaving { try await app.dispatch(event) }
      #expect(!monitor.hasFocusedChild)
      #expect(await app.activeTextInputSession.isActive)
      NSApp.sendEvent(try mouse(.leftMouseDown, at: inside, overlay, window))
      NSApp.sendEvent(try mouse(.leftMouseUp, at: inside, overlay, window))
      for event in host.pollEvents() { try await app.dispatch(event) }
      #expect(driver.actions.withLock { $0 }.contains("click"))
      #expect(!child.isHidden)
      await app.teardownNativeSurfaces()
      await pipeline.closeWindowResources()
    }

    @MainActor
    private func assertScaledGlass(
      _ overlay: FrontChromeOverlay, _ content: NSView, _ child: NSView
    ) throws -> (NSPoint, NSPoint) {
      let material = try #require(
        overlay.subviews.flatMap(\.subviews).first { $0 is NSGlassEffectView })
      let inside = overlay.convert(
        NSPoint(x: material.bounds.midX, y: material.bounds.midY), from: material)
      let outside = overlay.convert(NSPoint(x: 10, y: child.bounds.midY), from: child)
      #expect(material.bounds.width == 104 * 0.5)
      #expect(material.alphaValue == 0.5)
      let beyond = NSPoint(x: inside.x + 40, y: inside.y)
      #expect(overlay.hitTest(content.convert(beyond, from: overlay)) == nil)
      #expect(overlay.hitTest(content.convert(inside, from: overlay)) === overlay)
      #expect(overlay.hitTest(content.convert(outside, from: overlay)) == nil)
      return (inside, outside)
    }

    @MainActor
    private func scrollHitTest(
      _ overlay: FrontChromeOverlay, _ childPoint: NSPoint, _ pillPoint: NSPoint,
      _ window: NSWindow, _ placements: [NativeSurfacePlacement]
    ) throws {
      let input = MacNativeSurfaceInput()
      input.placements = placements
      let first = try mouse(.leftMouseDown, at: childPoint, overlay, window)
      let moved = try mouse(.leftMouseDown, at: pillPoint, overlay, window)
      var sample = MacScrollSample()
      sample.x = Float(childPoint.x)
      sample.y = Float(childPoint.y)
      sample.phase = MacScrollPhase.began.rawValue
      sample.deltaX = 14
      #expect(input.route(first, sample: sample, in: window) == .child)
      sample.x = Float(pillPoint.x)
      sample.y = Float(pillPoint.y)
      sample.phase = MacScrollPhase.changed.rawValue
      #expect(input.route(moved, sample: sample, in: window) == .child)
      sample.phase = MacScrollPhase.began.rawValue
      #expect(input.route(moved, sample: sample, in: window) == .parent)
      sample.x = Float(childPoint.x)
      sample.y = Float(childPoint.y)
      sample.deltaX = 0
      sample.deltaY = 4
      #expect(input.route(first, sample: sample, in: window) == .parent)
    }

    @MainActor
    private func mouse(
      _ type: NSEvent.EventType, at point: NSPoint, _ overlay: FrontChromeOverlay,
      _ window: NSWindow
    ) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type, location: overlay.convert(point, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
    }

    @MainActor
    private func shortcuts(
      _ child: ChildView, _ window: NSWindow, _ host: SDL3WindowHost,
      _ app: SerenaAppHost<AnyView>, _ driver: ChildDriver
    ) async throws {
      for marked in [true, false] {
        child.marked = marked
        let key = try #require(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "k", charactersIgnoringModifiers: "k",
            isARepeat: false, keyCode: 40
          ))
        NSApp.sendEvent(key)
        for event in host.pollEvents() { try await app.dispatch(event) }
        #expect(
          driver.actions.withLock { $0 }.filter { $0 == "shortcut" }.count == (marked ? 0 : 1))
      }
    }
  }
#endif

private final class ReentrantToken: Sendable {
  let context: NativeSurfaceContext
  init(_ context: NativeSurfaceContext) { self.context = context }
  deinit {
    context.wakeApp()
    context.resignFocus()
    (context.driver as? ChildDriver)?.lifecycle.withLock { $0.append("release") }
  }
}

private final class BlockedOperation: Sendable {
  let started = AsyncStream<Void>.makeStream()
  private let condition = OSConditionLock()
  private let released = Atomic(false)

  func run(_ driver: ChildDriver) {
    condition.withLock {
      started.continuation.yield()
      condition.wait { !released.load(ordering: .relaxed) }
    }
    driver.lifecycle.withLock { $0.append("finished") }
  }

  func release() {
    condition.withLock {
      released.store(true, ordering: .relaxed)
      condition.signal()
    }
  }
}

extension NativeSurfaceCoexistenceSpikeTests {
  @Test(
    "A busy operation finishes before dismantle and handle recycling",
    .timeLimit(.minutes(1)), arguments: [true, false])
  @AppActor
  func inFlightLease(placement: Bool) async throws {
    let driver = ChildDriver()
    let gate = BlockedOperation()
    let reconciler = NativeSurfaceReconciler()
    let root = AnyView(TestSurface(driver: driver).frame(width: 180, height: 120))
    let host = await SerenaAppHost.start(root: root)
    host.attachNativeSurfaceReconciler(reconciler, parentWindow: nil)
    defer { host.teardownNativeSurfaces() }
    _ = await host.commit()
    let context = try #require(driver.mounted.withLock { $0 })
    let operation: @Sendable () -> Void = { gate.run(driver) }
    if placement {
      driver.placementHook.withLock { $0 = operation }
    } else {
      context.enqueueMainThread(operation)
    }
    let (wakes, wake) = AsyncStream<Void>.makeStream()
    defer { host.setOnWakeNeeded(nil) }
    do {
      // Park only the native worker so AppActor can commit even on a single-core runner.
      let batch = host.nativeSurfacePlacements
      let worker = NativeWorker(name: "serena.lease") {
        reconciler.reconcile(batch)
        gate.started.continuation.finish()
      }
      defer {
        gate.release()
        worker?.join()
        driver.placementHook.withLock { $0 = nil }
      }
      try #require(worker != nil)
      var started = gate.started.stream.makeAsyncIterator()
      try #require(await started.next() != nil)
      host.root = AnyView(Color.clear)
      _ = await host.commit()
      host.root = root
      _ = await host.commit()
      try #require(driver.lifecycle.withLock { $0 } == ["make"])
      try #require(reconciler.activeSurfaceCount == 0)
      host.setOnWakeNeeded {
        if driver.lifecycle.withLock({ $0.last == "destroy" }) { wake.yield() }
      }
    }
    var iterator = wakes.makeAsyncIterator()
    try #require(await iterator.next() != nil)
    #expect(host.needsCommit)
    _ = await host.commit()
    #expect(driver.lifecycle.withLock { $0 } == ["make", "finished", "destroy", "make"])
    #expect(reconciler.activeSurfaceCount == 1)
  }

  @Test("Discarded operations can call back into their mount from deinit")
  @AppActor
  func reentry() async throws {
    let driver = ChildDriver()
    let reconciler = NativeSurfaceReconciler()
    let host = await SerenaAppHost.start(root: TestSurface(driver: driver, fail: true))
    host.attachNativeSurfaceReconciler(reconciler, parentWindow: nil)
    _ = await host.commit()
    #expect(driver.lifecycle.withLock { $0 } == ["make", "release"])
    let context = try #require(driver.mounted.withLock { $0 })
    reconciler.enqueueThread0Command { [token = ReentrantToken(context)] in _ = token }
    reconciler.destroyAll()
    #expect(driver.lifecycle.withLock { $0 } == ["make", "release", "release"])
    driver.mounted.withLock { $0 = nil }
    host.teardownNativeSurfaces()
  }

  @Test("Scrolling without commits hoists scaled chrome paint and hits above opaque siblings")
  @AppActor
  func scrollChrome() async throws {
    let driver = ChildDriver()
    let root = ZStack {
      ScrollView(showsIndicators: false) {
        VStack(spacing: 0) {
          Color.white.frame(width: 160, height: 128)
          TestSurface(driver: driver).frame(width: 160, height: 128)
        }
      }.id("scroll").frame(width: 160, height: 128)
      VStack {
        Color.white.frame(width: 100, height: 40).cornerRadius(20).id("pill")
          .nativeSurfaceOverlayChrome()
      }.frame(width: 100, height: 40).opacity(0.5).scaleEffect(0.5)
      // A diagonal control cannot use a rectangular OS cutout without swallowing
      // taps in the empty corners. It must stay in regular paint and hit order.
      Color.white.frame(width: 96, height: 12).rotationEffect(.degrees(45))
        .nativeSurfaceOverlayChrome()
      Color.black.frame(width: 160, height: 128).id("cover")
    }.frame(width: 160, height: 128)
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let host = await SerenaAppHost.start(
      root: root, width: 160, height: 128, reducedMotion: true, preferNativeWebGPU: false)
    let regions = Mutex<[FrontChromeRegion]>([])
    let pipeline = host.pipeline
    await pipeline.attachFrontChrome(layer: nil) { next in regions.withLock { $0 = next } }
    _ = try await host.commitAndRender(at: 0)
    let commit = await pipeline.lastCommitID
    #expect(host.nativeSurfacePlacements.first?.isEffectivelyVisible == false)
    #expect(regions.withLock { $0.isEmpty })
    await host.setScrollOffset(forKey: "scroll", offset: SIMD2(0, 128))
    _ = try await pipeline.renderFrame(at: 1)
    #expect(host.nativeSurfacePlacements.first?.isEffectivelyVisible == true)
    #expect(regions.withLock { $0.count } == 1)
    let pill = try #require(regions.withLock { $0.first })
    #expect(pill.rect == LayoutRect(x: 55, y: 54, width: 50, height: 20))
    #expect(pill.radius == 10)
    #expect(pill.opacity == 0.5)
    let image = try await pipeline.captureFramebuffer()
    let center = image.pixel(x: 80, y: 64)
    #expect(center.r > 80 && center.r < 230)
    #expect(image.pixel(x: 42, y: 64) == .black)
    #expect(await pipeline.pick(at: SIMD2(80, 64)).key == "pill")
    #expect(await pipeline.pick(at: SIMD2(42, 64)).key == "cover")
    await host.setScrollOffset(forKey: "scroll", offset: .zero)
    _ = try await pipeline.renderFrame(at: 2)
    #expect(host.nativeSurfacePlacements.first?.isEffectivelyVisible == false)
    #expect(regions.withLock { $0.isEmpty })
    #expect(await pipeline.lastCommitID == commit)
    host.teardownNativeSurfaces()
  }
}
