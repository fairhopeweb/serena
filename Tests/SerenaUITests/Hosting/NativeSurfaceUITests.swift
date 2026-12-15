import Observation
import SerenaA11y
import SerenaCore
import SerenaDesktop
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization
import Testing

@testable import SerenaUI

private final class MockCustomSurfaceDriver: NativeSurfaceDriver {
  private struct State: Sendable {
    var nextRaw: UInt64 = 100
    var active: Set<EmbeddedSurfaceHandle> = []
    var placements: [EmbeddedSurfaceHandle: [NativeSurfacePlacement]] = [:]
  }

  private let state = Mutex(State())
  var backendName: String { "mock-custom" }
  var isAvailable: Bool { true }
  var activeCount: Int { state.withLock { $0.active.count } }

  func createSurface(
    parentWindow _: NativeSurfaceHandle?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    state.withLock { current in
      let h = EmbeddedSurfaceHandle(rawValue: current.nextRaw)
      current.nextRaw += 1
      current.active.insert(h)
      return h
    }
  }

  func updatePlacement(_ placement: NativeSurfacePlacement, for handle: EmbeddedSurfaceHandle) {
    state.withLock { $0.placements[handle, default: []].append(placement) }
  }

  func placementHistory(for handle: EmbeddedSurfaceHandle) -> [NativeSurfacePlacement] {
    state.withLock { $0.placements[handle] ?? [] }
  }

  func captureSnapshot(
    for _: EmbeddedSurfaceHandle, maxWidth _: Int, maxHeight _: Int
  ) async -> NativeSurfaceSnapshot? { nil }

  func destroySurface(_ handle: EmbeddedSurfaceHandle) {
    state.withLock { _ = $0.active.remove(handle) }
  }
}

@AppActor
@Observable
private final class CustomSurfaceDemoModel {
  var tick: Int = 0
  var showSurface: Bool = true
}

@AppActor
private final class CustomRepresentableTracker {
  var events: [String] = []
  var lastZoom: Int = 0
}

private struct CustomTrackedSurface: NativeSurfaceRepresentable {
  let driver: MockCustomSurfaceDriver
  let tracker: CustomRepresentableTracker
  let zoom: Int

  final class Coordinator {
    var updateCount: Int = 0
  }

  @AppActor
  func makeCoordinator() -> Coordinator {
    tracker.events.append("makeCoordinator")
    return Coordinator()
  }

  @AppActor
  func surfaceDriver(in _: EnvironmentValues) -> any NativeSurfaceDriver { driver }

  @AppActor
  func makeSurface(
    context: NativeSurfaceContext
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    tracker.events.append("makeSurface")
    return try context.driver.createSurface(parentWindow: context.parentWindow)
  }

  @AppActor
  func updateSurface(_: EmbeddedSurfaceHandle, context _: NativeSurfaceContext) {
    tracker.events.append("updateSurface:\(zoom)")
    tracker.lastZoom = zoom
  }

  @AppActor
  static func dismantleSurface(
    _ handle: EmbeddedSurfaceHandle,
    coordinator _: Coordinator,
    driver: any NativeSurfaceDriver
  ) {
    driver.destroySurface(handle)
  }
}

private struct CustomTrackedHarnessView: View {
  let model: CustomSurfaceDemoModel
  let driver: MockCustomSurfaceDriver
  let tracker: CustomRepresentableTracker

  var body: some View {
    VStack {
      if model.showSurface {
        CustomTrackedSurface(driver: driver, tracker: tracker, zoom: model.tick + 1)
          .frame(width: 240, height: 160)
      }
    }
  }
}

@Suite("NativeSurfaceView, Clipping & Reconciler")
struct NativeSurfaceUITests {
  init() { ensureTestGPUBackendRegistered() }

  @Test(
    "ABI budgets: EnvironmentValues == 8 B, EnvironmentDependency <= 32 B, GPUInstance == 128 B"
  )
  func abiBudgetsPreserved() {
    #expect(MemoryLayout<EnvironmentValues>.size == 8)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
    #expect(MemoryLayout<GPUInstance>.size == 128)
  }

  @Test("NativeSurfaceView inside ScrollView synchronizes clipRect and hides when scrolled out")
  @AppActor
  func scrollViewClippingAndOffscreenHiding() async throws {
    let surfaceID = NativeSurfaceID.next()
    var recordedPlacements: [NativeSurfacePlacement] = []

    let host = await SerenaAppHost.start(
      root: ScrollView(.vertical) {
        VStack(spacing: 0) {
          Rectangle().fill(.blue).frame(height: 150)
          NativeSurfaceView(
            id: surfaceID,
            cornerRadius: 8,
            semanticLabel: "Embedded Slot",
            onPlacementChange: { recordedPlacements.append($0) }
          )
          .frame(height: 200)
          .id("embedded-slot")
          Rectangle().fill(.green).frame(height: 500)
        }
        .frame(width: 400)
      }
      .frame(width: 400, height: 250)
      .id("main-scroll"),
      width: 400,
      height: 250
    )

    _ = try await host.commitAndRender(at: 0.0)
    let initial = try #require(host.nativeSurfacePlacements.first)
    #expect(initial.id == surfaceID)
    #expect(initial.cornerRadius == 8)
    #expect(initial.rect.y == 150)
    #expect(initial.clipRect.y == 150)
    #expect(initial.clipRect.height == 100)
    #expect(initial.isEffectivelyVisible)
    #expect(!recordedPlacements.isEmpty)

    await host.setScrollOffset(forKey: "main-scroll", offset: SIMD2(0, 100))
    let mid = try #require(host.nativeSurfacePlacements.first)
    #expect(mid.rect.y == 50)
    #expect(mid.clipRect.y == 50)
    #expect(mid.clipRect.height == 200)
    #expect(mid.isEffectivelyVisible)

    await host.setScrollOffset(forKey: "main-scroll", offset: SIMD2(0, 400))
    let hidden = try #require(host.nativeSurfacePlacements.first)
    #expect(hidden.clipRect.height == 0)
    #expect(hidden.isHidden)
    #expect(!hidden.isEffectivelyVisible)

    await host.setScrollOffset(forKey: "main-scroll", offset: SIMD2(0, 0))
    let restored = try #require(host.nativeSurfacePlacements.first)
    #expect(restored.clipRect.height == 100)
    #expect(!restored.isHidden)
    #expect(restored.isEffectivelyVisible)
  }

  @Test("NativeSurfaceRepresentable lifecycle: make -> update -> dismantle")
  @AppActor
  func nativeSurfaceRepresentableLifecycle() async throws {
    let driver = MockCustomSurfaceDriver()
    let tracker = CustomRepresentableTracker()
    let model = CustomSurfaceDemoModel()

    let host = await SerenaAppHost.start(
      root: CustomTrackedHarnessView(model: model, driver: driver, tracker: tracker),
      width: 400,
      height: 300
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(driver.activeCount == 1)
    #expect(tracker.events == ["makeCoordinator", "makeSurface", "updateSurface:1"])
    #expect(host.nativeSurfacePlacements.count == 1)

    model.tick = 4
    _ = try await host.commitAndRender(at: 0.1)
    #expect(driver.activeCount == 1)
    #expect(
      tracker.events == ["makeCoordinator", "makeSurface", "updateSurface:1", "updateSurface:5"]
    )

    model.showSurface = false
    _ = try await host.commitAndRender(at: 0.2)
    #expect(driver.activeCount == 0)
    #expect(host.nativeSurfacePlacements.isEmpty)
  }

  @Test("Child surfaces retain a typed display and window pair only while the host is alive")
  func typedWindowParent() {
    let display = NativeSurfaceHandle(bitPattern: 31)
    let window = NativeSurfaceHandle(bitPattern: 32)
    let x11 = NativeSurfaceDescriptor.xlib(display: display, window: 32)
    let xHost = NativeSurfaceReconciler(parentDescriptor: x11)
    #expect(xHost.parentDescriptor == x11)
    #expect(xHost.parentWindow == nil)
    xHost.destroyAll()
    #expect(xHost.parentDescriptor == nil)
    for parent in [
      NativeSurfaceDescriptor.win32(hinstance: display, hwnd: window),
      .wayland(display: display, surface: window),
    ] {
      let host = NativeSurfaceReconciler(parentDescriptor: parent)
      #expect(host.parentWindow == window)
      host.destroyAll()
      #expect(host.parentWindow == nil)
    }
  }

  @Test("NativeSurfaceReconciler diffs placements in O(surfaces) and destroys all on teardown")
  func reconcilerDiffsAndDestroysAll() throws {
    let driver = MockCustomSurfaceDriver()
    let reconciler = NativeSurfaceReconciler()
    let id = NativeSurfaceID.next()
    let handle = try driver.createSurface(parentWindow: nil)
    reconciler.bind(id: id, driver: driver, handle: handle)
    #expect(reconciler.activeSurfaceCount == 1)

    let p1 = NativeSurfacePlacement(
      id: id, rect: LayoutRect(x: 10, y: 20, width: 300, height: 200)
    )
    reconciler.reconcile([p1])
    reconciler.reconcile([p1])
    #expect(driver.placementHistory(for: handle).count == 1)

    let p2 = NativeSurfacePlacement(
      id: id, rect: LayoutRect(x: 10, y: 40, width: 300, height: 200), isOccludedByOverlay: true
    )
    reconciler.reconcile([p2])
    #expect(driver.placementHistory(for: handle).count == 2)
    #expect(driver.placementHistory(for: handle).last?.isOccludedByOverlay == true)

    reconciler.destroyAll()
    #expect(reconciler.activeSurfaceCount == 0)
    #expect(driver.activeCount == 0)
  }

  @Test("Blocker 6 regression: stale async occlusion snapshot never overwrites newer epoch")
  @AppActor
  func staleAsyncOcclusionSnapshotNeverOverwritesNewerEpoch() async throws {
    let driver = ControlledAsyncSnapshotDriver()
    let model = OcclusionEpochDemoModel()
    let host = await SerenaAppHost.start(
      root: OcclusionEpochHarnessView(model: model, driver: driver),
      width: 400,
      height: 300,
      theme: .light,
      reducedMotion: true
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(driver.capturedCount == 0)

    // Epoch 1: occlude -> starts capture A and suspends inside commit(at: 0.1).
    model.showSheet = true
    let commitATask = Task { @AppActor in
      _ = await host.commit(at: 0.1)
    }
    defer { driver.resumeAllPendingAsNil() }
    try await driver.waitForRequestCount(1)

    // While capture A is suspended, un-occlude (epoch 2) and re-occlude (epoch 3 -> capture B).
    model.showSheet = false
    _ = await host.commit(at: 0.2)
    model.showSheet = true
    let commitBTask = Task { @AppActor in
      _ = await host.commit(at: 0.3)
    }
    try await driver.waitForRequestCount(2)

    // Resolve capture B FIRST (bright green) -> must appear in the framebuffer.
    driver.resolveRequest(at: 1, fill: SIMD4(20, 230, 40, 255))
    await commitBTask.value
    _ = try await host.renderFrame(at: 0.45)

    let fbAfterB = await host.pipeline.framebuffer()
    let sampleX = 360
    let sampleY = 30
    let greenPx = fbAfterB.pixel(x: sampleX, y: sampleY)
    #expect(Int(greenPx.g) > Int(greenPx.r) + 80)

    // Now resolve STALE capture A (bright red) AFTER capture B completed -> must be discarded!
    driver.resolveRequest(at: 0, fill: SIMD4(240, 20, 20, 255))
    await commitATask.value
    _ = try await host.commitAndRender(at: 0.55)

    let fbAfterStaleA = await host.pipeline.framebuffer()
    let finalPx = fbAfterStaleA.pixel(x: sampleX, y: sampleY)
    #expect(Int(finalPx.g) > Int(finalPx.r) + 80)
    #expect(finalPx == greenPx)

    // Un-occlude -> cached snapshot is cleared cleanly.
    model.showSheet = false
    _ = try await host.commitAndRender(at: 0.65)
    #expect(host.nativeSurfacePlacements.first?.isOccludedByOverlay == false)
  }
}

private final class ControlledAsyncSnapshotDriver: NativeSurfaceDriver {
  private struct Entry: @unchecked Sendable {
    var continuation: CheckedContinuation<NativeSurfaceSnapshot?, Never>?
    var width: Int
    var height: Int
  }

  private struct TimeoutError: Error, CustomStringConvertible {
    let expected: Int
    var description: String { "Timed out waiting for \(expected) async snapshot requests" }
  }

  private struct Waiter: Sendable {
    let expected: Int
    let continuation: CheckedContinuation<Void, Never>
  }

  private struct State: Sendable {
    var nextRaw: UInt64 = 1
    var requests: [Entry] = []
    var totalRequests: Int = 0
    var waiters: [Waiter] = []
  }

  private let state = Mutex(State())
  var backendName: String { "controlled-async-snapshot" }
  var isAvailable: Bool { true }
  var capturedCount: Int { state.withLock { $0.totalRequests } }

  func createSurface(
    parentWindow _: NativeSurfaceHandle?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    state.withLock { current in
      let h = EmbeddedSurfaceHandle(rawValue: current.nextRaw)
      current.nextRaw += 1
      return h
    }
  }

  func updatePlacement(_: NativeSurfacePlacement, for _: EmbeddedSurfaceHandle) {}

  func captureSnapshot(
    for _: EmbeddedSurfaceHandle,
    maxWidth: Int,
    maxHeight: Int
  ) async -> NativeSurfaceSnapshot? {
    let w = min(max(maxWidth, 1), 128)
    let h = min(max(maxHeight, 1), 128)
    return await withCheckedContinuation { continuation in
      let readyWaiters: [CheckedContinuation<Void, Never>] = state.withLock { current in
        current.totalRequests += 1
        current.requests.append(Entry(continuation: continuation, width: w, height: h))
        let count = current.requests.count
        var ready: [CheckedContinuation<Void, Never>] = []
        current.waiters.removeAll { waiter in
          if count >= waiter.expected {
            ready.append(waiter.continuation)
            return true
          }
          return false
        }
        return ready
      }
      for waiter in readyWaiters {
        waiter.resume()
      }
    }
  }

  func destroySurface(_: EmbeddedSurfaceHandle) {}

  @concurrent
  func waitForRequestCount(_ expected: Int) async throws {
    if state.withLock({ $0.requests.count >= expected }) { return }
    let reached = await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        await withCheckedContinuation { continuation in
          let alreadyMet: Bool = self.state.withLock { current in
            if current.requests.count >= expected {
              return true
            }
            current.waiters.append(Waiter(expected: expected, continuation: continuation))
            return false
          }
          if alreadyMet {
            continuation.resume()
          }
        }
        return true
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(60))
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      if !first {
        let stale: [CheckedContinuation<Void, Never>] = self.state.withLock { current in
          let drained = current.waiters.map(\.continuation)
          current.waiters.removeAll()
          return drained
        }
        for waiter in stale {
          waiter.resume()
        }
      }
      return first
    }
    if !reached {
      throw TimeoutError(expected: expected)
    }
  }

  func resolveRequest(at index: Int, fill: SIMD4<UInt8>) {
    let resolved: (CheckedContinuation<NativeSurfaceSnapshot?, Never>, Int, Int)? = state.withLock {
      current in
      guard index >= 0 && index < current.requests.count else { return nil }
      guard let cont = current.requests[index].continuation else { return nil }
      current.requests[index].continuation = nil
      return (cont, current.requests[index].width, current.requests[index].height)
    }
    guard let (continuation, width, height) = resolved else { return }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    var i = 0
    while i < bytes.count {
      bytes[i] = fill.x
      bytes[i + 1] = fill.y
      bytes[i + 2] = fill.z
      bytes[i + 3] = fill.w
      i += 4
    }
    continuation.resume(
      returning: NativeSurfaceSnapshot(width: width, height: height, rgba: bytes)
    )
  }

  func resumeAllPendingAsNil() {
    let pending: [CheckedContinuation<NativeSurfaceSnapshot?, Never>] = state.withLock { current in
      var drained: [CheckedContinuation<NativeSurfaceSnapshot?, Never>] = []
      for idx in current.requests.indices {
        if let cont = current.requests[idx].continuation {
          current.requests[idx].continuation = nil
          drained.append(cont)
        }
      }
      return drained
    }
    for continuation in pending {
      continuation.resume(returning: nil)
    }
  }
}

@AppActor
@Observable
private final class OcclusionEpochDemoModel {
  var showSheet: Bool = false
}

private struct ControlledAsyncSurface: NativeSurfaceRepresentable {
  let driver: ControlledAsyncSnapshotDriver

  @AppActor
  func surfaceDriver(in _: EnvironmentValues) -> any NativeSurfaceDriver { driver }

  @AppActor
  func makeSurface(
    context: NativeSurfaceContext
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    try context.driver.createSurface(parentWindow: context.parentWindow)
  }

  @AppActor
  func updateSurface(_: EmbeddedSurfaceHandle, context _: NativeSurfaceContext) {}
}

private struct OcclusionEpochHarnessView: View {
  let model: OcclusionEpochDemoModel
  let driver: ControlledAsyncSnapshotDriver

  var body: some View {
    VStack {
      ControlledAsyncSurface(driver: driver)
        .frame(width: 400, height: 300)
        .id("epoch-surface")
    }
    .sheet(
      isPresented: Binding(
        get: { model.showSheet },
        set: { model.showSheet = $0 }
      )
    ) {
      Text("Epoch Sheet")
        .frame(width: 140, height: 80)
        .id("epoch-sheet")
    }
  }
}

extension NativeSurfaceUITests {
  @Test("Snapshot capture reserves custom surface bounds without making or updating a surface")
  @AppActor
  func captureDoesNotMount() async throws {
    let driver = MockCustomSurfaceDriver()
    let tracker = CustomRepresentableTracker()
    let surface = CustomTrackedSurface(driver: driver, tracker: tracker, zoom: 1)
    _ = try await SnapshotRenderer.capture(view: surface, size: SIMD2(32, 16))
    #expect(tracker.events.isEmpty)
    #expect(driver.activeCount == 0)
  }
}
