import SerenaCore
import SerenaDesktop
import SerenaGPU
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

private struct SnapshotContent: View {
  @Environment(\.tintColor) private var color
  @Environment(\.viewportSize) private var viewport

  var body: some View {
    GeometryReader { proxy in
      (color ?? .red).frame(width: proxy.size.x * 0.5, height: viewport.y)
    }
    .frame(width: 12, height: 10)
  }
}

@Suite("Offscreen snapshots")
struct SnapshotRendererTests {
  @Test("Scale, viewport, environment and geometry settle without mounting a live view")
  @AppActor
  func environment() async throws {
    var appeared = false
    let image = try await SnapshotRenderer.capture(
      view: SnapshotContent().onAppear { appeared = true },
      size: SIMD2(20, 10), scale: 2,
      environment: EnvironmentValues(viewportSize: SIMD2(4, 3), tintColor: .white)
    )
    #expect(!appeared)
    #expect(image.width == 40)
    #expect(image.height == 20)
    #expect(image.pixel(x: 4, y: 17) == .white)
    #expect(image.pixel(x: 14, y: 5) == .clear)
  }

  @Test("100 captures share Metal pipelines and release every per-capture GPU allocation")
  @AppActor
  func residency() async throws {
    let renderer = SnapshotRenderer()
    let window = SerenaGPUBackend(width: 10, height: 10)
    let windowCache = window.metalPipelineCacheID
    defer { window.closeGPUResources() }
    if GPUTestEnvironment.requiresGPU { try #require(window.isUsingHardwareGPU) }
    var owners: Set<UInt64> = []
    for index in 0..<100 {
      let width = 16 + index % 5
      let color: Color = index.isMultiple(of: 2) ? .black : .white
      let image = try await renderer.capture(
        view: color.layerIsolation(), size: SIMD2(Float(width), 10)
      )
      #expect(image.width == width)
      #expect(image.pixel(x: 4, y: 4) == (index.isMultiple(of: 2) ? .black : .white))
      #expect(renderer.lastMetalPipelineCacheID == windowCache)
      if window.isUsingHardwareGPU {
        let owner = try #require(renderer.lastOwnerID)
        #expect(owners.insert(owner).inserted)
        #expect(MemoryRegistry.shared.snapshot().gpuOwners[owner] == nil)
      }
    }
    if window.adapterInfo.backendKind == .metalNative { #expect(windowCache != nil) }
    let retained = MemoryRegistry.shared.snapshot().gpuOwners.keys
    #expect(owners.isDisjoint(with: retained))
  }

  @Test("Nonfinite and overflowing dimensions fail before target allocation")
  @AppActor
  func invalid() async {
    let renderer = SnapshotRenderer()
    for value: Float in [.infinity, .nan, 0, -8, .greatestFiniteMagnitude] {
      await #expect(throws: SerenaGPUError.self) {
        _ = try await renderer.capture(view: Color.blue, size: SIMD2(value, 8), scale: 2)
      }
    }
    await #expect(throws: SerenaGPUError.self) {
      _ = try await renderer.capture(view: Color.blue, size: SIMD2(16, 8), scale: .nan)
    }
    #expect(renderer.lastOwnerID == nil)
  }
}

@AppActor
private final class CaptureHandle {
  var task: Task<RGBA8Framebuffer, any Error>?
}

private struct CancelCapture: View {
  let handle: CaptureHandle

  var body: some View {
    handle.task?.cancel()
    return Box()
  }
}

extension SnapshotRendererTests {
  @Test("Cancellation while lowering releases the allocated GPU owner")
  @AppActor
  func cancelCapture() async throws {
    let renderer = SnapshotRenderer()
    let handle = CaptureHandle()
    let task = Task { @AppActor in
      try await renderer.capture(view: CancelCapture(handle: handle), size: SIMD2(20, 10))
    }
    handle.task = task
    await #expect(throws: CancellationError.self) { _ = try await task.value }
    if GPUTestEnvironment.requiresGPU { try #require(renderer.lastOwnerID != nil) }
    if let owner = renderer.lastOwnerID {
      #expect(MemoryRegistry.shared.snapshot().gpuOwners[owner] == nil)
    }
  }
}
