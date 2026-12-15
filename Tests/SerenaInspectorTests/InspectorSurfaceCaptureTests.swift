import SerenaCore
import SerenaGPU
import SerenaRender
import SerenaRuntime
import SerenaUI
import Synchronization
import Testing

@testable import SerenaInspector

// The shader registry mutation test invalidates every outstanding custom shader replay.
@Suite("Inspector direct surface capture", .serialized)
struct InspectorSurfaceCaptureTests {
  @AppActor
  @Test func firstPresentAndRenderOnlyUpdates() async throws {
    let fixture = try await SurfaceFixture()
    let host = fixture.host
    let pipeline = host.pipeline
    let commit = await host.commit(at: 0)
    _ = try await pipeline.renderAndPresentFrame(at: 0, recordTrace: true)
    #expect(!host.needsCommit)
    #expect(fixture.counts.readbacks == 0)
    #expect(await pipeline.framebuffer().pixel(x: 16, y: 12).a == 0)
    let tree = try await fixture.adapter.handle(method: "tree.dump", params: nil)
    let clock = host.clock.now
    let first = try await fixture.capture()
    #expect(first.pixel(x: 16, y: 12).r == 255)
    #expect(first.pixel(x: 16, y: 12).g == 0)
    #expect(try await fixture.capture(flush: false) == first)
    #expect(fixture.counts.readbacks == 1)
    #expect(await pipeline.renderedFrameCount == 1)

    fixture.color.set(.white)
    _ = try await pipeline.renderAndPresentFrame(at: 0.1, recordTrace: true)
    fixture.color.set(.black)
    #expect(fixture.counts.readbacks == 1)
    #expect(await pipeline.framebuffer() == first)
    let second = try await fixture.capture(flush: false)
    #expect(second.pixel(x: 16, y: 12).g == 255)
    #expect(try await PNGCodec.decode(host.capturePNG()) == second)
    #expect(fixture.counts.readbacks == 2)
    #expect(fixture.counts.presents == 2)
    #expect(host.clock.now == clock)
    #expect(!host.needsCommit)
    #expect(await pipeline.renderedFrameCount == 2)
    #expect(await pipeline.lastCommitID == commit)
    #expect(await pipeline.recentFrameProfiles().count == 2)
    let trace = try await fixture.adapter.handle(method: "trace.export", params: nil)
    #expect(trace["frameCount"]?.intValue == 2)
    #expect(try await fixture.adapter.handle(method: "tree.dump", params: nil) == tree)
  }

  @AppActor
  @Test func visualToolsUsePresentedPixelsWithoutFlushingDirtyState() async throws {
    let fixture = try await SurfaceFixture()
    let host = fixture.host
    let pipeline = host.pipeline
    try await host.commitAndRender(at: 0)
    let baseline = try await host.capturePNG()
    fixture.color.set(.black)
    _ = try await pipeline.renderAndPresentFrame(at: 0.1)
    host.invalidateAllSubtrees()
    let diff = try await fixture.adapter.handle(
      method: "pixel.diff",
      params: .object([
        "baselineBase64": .string(Base64Codec.encode(baseline)), "flush": .bool(false),
      ])
    )
    #expect(diff["matched"]?.boolValue == false)
    #expect(host.needsCommit)
    fixture.color.set(.white)
    _ = try await pipeline.renderAndPresentFrame(at: 0.2)
    let overlay = try await fixture.adapter.handle(
      method: "layout.overlay", params: .object(["flush": .bool(false)]))
    let image = try PNGCodec.decode(
      Base64Codec.decode(try #require(overlay["pngBase64"]?.stringValue)))
    #expect(image.pixel(x: 16, y: 12).r == 255)
    #expect(host.needsCommit)
    #expect(await pipeline.renderedFrameCount == 3)
    #expect(await pipeline.lastCommitID == 1)
    fixture.color.set(.black)
    let flushed = try await fixture.capture()
    #expect(flushed.pixel(x: 16, y: 12).r == 0)
    #expect(!host.needsCommit)
    #expect(await pipeline.lastCommitID == 2)
    #expect(fixture.counts.presents == 2)
  }

  @AppActor
  @Test func resizeHiddenStripAndClose() async throws {
    let fixture = try await SurfaceFixture()
    let pipeline = fixture.host.pipeline
    await fixture.host.commit(at: 0)
    _ = try await pipeline.renderAndPresentFrame(at: 0)
    try await pipeline.resizeSurface(width: 36, height: 27)
    #expect(try await fixture.capture().width == 32)
    _ = try await pipeline.renderAndPresentFrame(at: 1)
    await pipeline.trimGPUResources(hidden: true)
    let clock = fixture.host.clock.now
    await #expect(throws: SerenaGPUError.self) {
      try await fixture.adapter.handle(
        method: "capture.strip", params: .object(["frameCount": .int(2)]))
    }
    #expect(fixture.host.clock.now == clock)
    let strip = try await fixture.adapter.handle(
      method: "capture.strip", params: .object(["frameCount": .int(1)]))
    #expect(strip["width"]?.intValue == 36)
    #expect(strip["height"]?.intValue == 27)
    #expect(fixture.counts.hidden)
    #expect(fixture.counts.presents == 2)
    #expect(fixture.counts.readbacks == 2)
    _ = try await pipeline.renderAndPresentFrame(at: 2)
    await pipeline.closeWindowResources()
    await #expect(throws: SerenaGPUError.self) { try await fixture.capture(flush: false) }
    #expect(fixture.counts.readbacks == 2)
    #expect(fixture.counts.presents == 3)
  }
}

extension InspectorSurfaceCaptureTests {
  @AppActor
  @Test func animatedEffectMatchesReferenceAtLastRenderedTime() async throws {
    ensureTestGPUBackendRegistered()
    let fixture = try await SurfaceFixture()
    let host = fixture.host
    let root = Box().frame(width: 32, height: 24).background(.black).shimmerEffect()
    host.root = root
    let reference = await SerenaAppHost.start(root: root, width: 32, height: 24)
    await host.commit(at: 0)
    await reference.commit(at: 0)
    var images: [RGBA8Framebuffer] = []
    for time in [0.13, 0.47] {
      _ = try await host.pipeline.renderAndPresentFrame(at: time)
      try await reference.renderFrame(at: time)
      host.clock.advance(by: .seconds(1))
      let image = try await fixture.capture()
      #expect(image == (await reference.pipeline.framebuffer()))
      images.append(image)
    }
    #expect(images[0] != images[1])
    #expect(await host.pipeline.renderedFrameCount == 2)
    #expect(await host.pipeline.lastCommitID == 1)
  }

  @AppActor
  @Test func suboptimalPresentationStillHasVisiblePixels() async throws {
    let fixture = try await SurfaceFixture()
    fixture.counters.value.withLock { $0.status = .suboptimalPresented }
    await fixture.host.commit(at: 0)
    let pipeline = fixture.host.pipeline
    let result = try await pipeline.renderAndPresentFrame(at: 0)
    #expect(result.status == .suboptimalPresented)
    #expect(fixture.counts.readbacks == 0)
    let image = try await fixture.capture()
    #expect(image.width == 32 && image.height == 24)
    #expect(image.pixel(x: 16, y: 12) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    #expect(fixture.counts.readbacks == 1)
    #expect(fixture.counts.presents == 1)
    #expect(await pipeline.renderedFrameCount == 1)

    fixture.counters.value.withLock { $0.drawableSize = SIMD2(35, 26) }
    _ = try await pipeline.renderAndPresentFrame(at: 1)
    let resized = try await fixture.capture(flush: false)
    #expect(resized.width == 35 && resized.height == 26)
    #expect(resized.pixel(x: 16, y: 12) == image.pixel(x: 16, y: 12))
  }

  @AppActor
  @Test func hiddenDirtyStripAndErrorsKeepResourcesTrimmed() async throws {
    let fixture = try await SurfaceFixture()
    let host = fixture.host
    await host.commit(at: 0)
    _ = try await host.pipeline.renderAndPresentFrame(at: 0)
    await host.pipeline.trimGPUResources(hidden: true)
    fixture.counters.value.withLock { $0.fail = true }
    await #expect(throws: SerenaGPUError.self) { try await fixture.capture() }
    #expect(fixture.counts.hidden)
    fixture.counters.value.withLock { $0.fail = false }
    host.invalidateAllSubtrees()
    _ = try await fixture.capture()
    #expect(fixture.counts.hidden)
    _ = try await fixture.adapter.handle(
      method: "capture.strip", params: .object(["frameCount": .int(2)]))
    #expect(fixture.counts.hidden)
    #expect(fixture.counts.presents == 1)
    #expect(fixture.counts.readbacks == 3)
    for status in [SurfaceFrameStatus.skippedOccluded, .needsReconfigure] {
      fixture.counters.value.withLock { $0.status = status }
      _ = try await host.pipeline.renderAndPresentFrame(at: 1)
      await #expect(throws: SerenaGPUError.self) { try await fixture.capture() }
    }
  }

  @AppActor
  @Test func atlasChangesDoNotReplayOldIndices() async throws {
    let fixture = try await SurfaceFixture()
    let pipeline = fixture.host.pipeline
    let red = RGBA8Framebuffer(width: 1, height: 1, clear: RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    let blue = RGBA8Framebuffer(width: 1, height: 1, clear: RGBA8Pixel(r: 0, g: 0, b: 255, a: 255))
    for (index, pages) in [[red], [blue], []].enumerated() {
      await pipeline.apply(
        SceneCommit(
          commitID: UInt64(index + 1), timestamp: Double(index), viewport: SIMD2(32, 24),
          targets: [], nodes: [], atlasImagePages: pages))
      if index != 0 {
        await #expect(throws: SerenaGPUError.self) { try await fixture.capture(flush: false) }
        #expect(fixture.counts.readbacks == 0)
      }
      _ = try await pipeline.renderAndPresentFrame(at: Double(index))
      await pipeline.trimGPUResources(hidden: true)
    }
    _ = try await fixture.capture(flush: false)
    #expect(fixture.counts.readbacks == 1)
  }

  @AppActor
  @Test func registryMutationRejectsCustomReplay() async throws {
    let fixture = try await SurfaceFixture()
    let host = fixture.host
    let registry = EffectRegistry()
    await Self.install(registry, on: host.pipeline)
    for source in [registry, EffectRegistry.shared] {
      let id = source.register(name: "capture-test")
      host.root = Box().frame(width: 32, height: 24).shaderEffect(ShaderEffectSpec(shaderID: id))
      await host.commit(at: 0)
      _ = try await host.pipeline.renderAndPresentFrame(at: 0)
      source.unregister(id)
      await #expect(throws: SerenaGPUError.self) { try await fixture.capture(flush: false) }
      #expect(fixture.counts.readbacks == 0)
    }
  }

  @RenderActor
  private static func install(_ registry: EffectRegistry, on pipeline: RenderPipeline) {
    pipeline.effectRegistry = registry
  }

  @RenderActor
  @Test func hardwareReplayAndDeferredReadbackDoNotCountAsFrames() throws {
    let gpu = SerenaGPUBackend(width: 16, height: 12, preferNativeWebGPU: true)
    guard gpu.isUsingHardwareGPU else {
      #expect(SerenaConfiguration.environmentVariable("SERENA_REQUIRE_GPU") != "1")
      return
    }
    let globals = GlobalsUniform(viewport: SIMD2(12, 12), splitTime: .zero)
    let drawable = GlobalsUniform(viewport: SIMD2(16, 12), splitTime: .zero)
    let white = [GPUInstance.roundedRect(rect: SIMD4(0, 0, 16, 12), fill: .white)]
    let black: [GPUInstance] = [
      .roundedRect(rect: SIMD4(0, 0, 16, 12), fill: .black),
      .layerBegin(rect: SIMD4(9, 0, 7, 12), opacity: 0.5),
      .roundedRect(rect: SIMD4(9, 0, 7, 12), fill: .white), .layerEnd(),
    ]
    try gpu.submitWithoutReadback(globals: globals, instances: white.span)
    gpu.invalidateDamage()
    let plan = gpu.lastFramePlan
    let timings = gpu.lastSubmitTimings
    #expect(try gpu.captureFramebuffer().pixel(x: 8, y: 6).r == 255)
    try gpu.readbackSurfaceFrame(globals: drawable, instances: black.span, effects: [])
    let image = try gpu.captureFramebuffer()
    #expect(image.width == 16)
    #expect(image.pixel(x: 10, y: 6).r > 100)
    #expect(image.pixel(x: 14, y: 6) == RGBA8Pixel(r: 0, g: 0, b: 0, a: 255))
    #expect(gpu.lastFramePlan == plan)
    #expect(gpu.lastSubmitTimings == timings)
    gpu.invalidateDamage()
    try gpu.submitWithoutReadback(globals: globals, instances: white.span)
    #expect(gpu.lastFramePlan.frameIndex == plan.frameIndex + 1)
    gpu.trimGPUResources(hidden: true)
    #expect(throws: SerenaGPUError.self) { try gpu.captureFramebuffer() }
  }
}

extension InspectorSurfaceCaptureTests {
  @AppActor
  @Test func changedExternalImageOrAuxiliaryRejectsReplay() async throws {
    let textures = ExternalTextureRegistry.shared
    let descriptor = ExternalTextureDescriptor(width: 1, height: 1, pixelFormat: .rgba8Unorm)
    let shaders = EffectRegistry()
    let shader = shaders.register(name: "capture-texture") { _, _, _, _, _, sample in
      sample(1, SIMD2(repeating: 0.5))
    }
    for auxiliary in [false, true] {
      let fixture = try await SurfaceFixture()
      let host = fixture.host
      let red = RGBA8Pixel(r: 255, g: 0, b: 0, a: 255)
      let blue = RGBA8Pixel(r: 0, g: 0, b: 255, a: 255)
      let frame = Mutex(RGBA8Framebuffer(width: 1, height: 1, clear: red))
      let id = try textures.register(descriptor: descriptor) { frame.withLock { $0 } }
      defer { textures.unregister(id: id) }
      if auxiliary {
        await Self.install(shaders, on: host.pipeline)
        host.root = Box().frame(width: 32, height: 24)
          .shaderEffect(ShaderEffectSpec(shaderID: shader, auxiliary1: id))
      } else {
        host.root = ExternalTextureView(id: id).frame(width: 32, height: 24)
      }
      await host.commit(at: 0)
      _ = try await host.pipeline.renderAndPresentFrame(at: 0)
      frame.withLock { $0.clear(to: blue) }
      textures.publish(id: id)
      await #expect(throws: SerenaGPUError.self) { try await fixture.capture(flush: false) }
      #expect(fixture.counts.readbacks == 0)
      _ = try await host.pipeline.renderAndPresentFrame(at: 1)
      let other = try textures.register(descriptor: descriptor) { nil }
      textures.publish(id: other)
      textures.unregister(id: other)
      let captured = try await fixture.capture(flush: false)
      #expect(captured.pixel(x: 16, y: 12) == blue)
      _ = try await host.pipeline.renderAndPresentFrame(at: 2)
      textures.unregister(id: id)
      await #expect(throws: SerenaGPUError.self) { try await fixture.capture(flush: false) }
      #expect(fixture.counts.readbacks == 1)
    }
  }

  @AppActor
  @Test func publicationDuringReadbackCannotCacheStalePixels() async throws {
    let fixture = try await SurfaceFixture()
    let textures = ExternalTextureRegistry.shared
    let publishing = Mutex<ExternalTextureID?>(nil)
    let id = try textures.register(
      descriptor: .init(width: 1, height: 1, pixelFormat: .rgba8Unorm)
    ) {
      if let id = publishing.withLock({ $0 }) { textures.publish(id: id) }
      return .init(width: 1, height: 1, clear: .white)
    }
    defer { textures.unregister(id: id) }
    fixture.host.root = ExternalTextureView(id: id).frame(width: 32, height: 24)
    await fixture.host.commit(at: 0)
    _ = try await fixture.host.pipeline.renderAndPresentFrame(at: 0)
    publishing.withLock { $0 = id }
    await #expect(throws: SerenaGPUError.self) { try await fixture.capture(flush: false) }
    publishing.withLock { $0 = nil }
    await #expect(throws: SerenaGPUError.self) { try await fixture.capture(flush: false) }
    #expect(fixture.counts.readbacks == 1)
    _ = try await fixture.host.pipeline.renderAndPresentFrame(at: 1)
    #expect(try await fixture.capture(flush: false).pixel(x: 16, y: 12) == .white)
  }
}

@AppActor
private struct SurfaceFixture {
  let color = Live<Color>(Color(red: 1, green: 0, blue: 0, alpha: 1))
  let host: SerenaAppHost<StyledView>
  let adapter: AppHostInspectorAdapter<StyledView>
  let counters = SurfaceCounters()
  var counts: SurfaceCounters.Counts { counters.value.withLock { $0 } }

  init() async throws {
    let pipeline = try await Self.makePipeline(counters)
    host = SerenaAppHost(
      root: Box().frame(width: 32, height: 24).background(.white).liveColor(color).id("box"),
      session: AppSession(pipeline: pipeline), viewport: SIMD2(32, 24))
    adapter = AppHostInspectorAdapter(host: host)
  }

  @RenderActor
  private static func makePipeline(_ counters: SurfaceCounters) throws -> RenderPipeline {
    let pipeline = RenderPipeline(width: 32, height: 24, backend: SurfaceBackend(counters))
    try pipeline.attachSurface(
      .metalLayer(NativeSurfaceHandle(bitPattern: 0)), width: 32, height: 24)
    return pipeline
  }

  func capture(flush: Bool = true) async throws -> RGBA8Framebuffer {
    let reply = try await adapter.handle(
      method: "capture.png", params: .object(["flush": .bool(flush)]))
    let image = try PNGCodec.decode(Base64Codec.decode(try #require(reply["data"]?.stringValue)))
    #expect(reply["width"]?.intValue == Int64(image.width))
    #expect(reply["height"]?.intValue == Int64(image.height))
    return image
  }
}

private final class SurfaceCounters: Sendable {
  struct Counts: Sendable {
    var presents = 0
    var readbacks = 0
    var hidden = false
    var fail = false
    var status = SurfaceFrameStatus.presented
    var drawableSize: SIMD2<Int>?
  }
  let value = Mutex(Counts())
}

private final class SurfaceHandle: GPUSurfaceHandle {
  let counters: SurfaceCounters
  init(_ counters: SurfaceCounters) { self.counters = counters }
  var suboptimalPresentedSize: SIMD2<Int> {
    counters.value.withLock { $0.drawableSize } ?? SIMD2(width, height)
  }
  var lifecycle: SurfaceLifecycleMachine.State = .unconfigured
  var width: Int { lifecycle.width }
  var height: Int { lifecycle.height }
  var isConfigured: Bool { lifecycle.isConfigured }
  var transparent: Bool { false }

  func configure(
    width: Int, height: Int, presentMode _: SurfacePresentMode, transparent _: Bool
  ) throws(SerenaGPUError) {
    lifecycle.send(.configured(width: width, height: height))
  }
}

/// Presents to a distinct sink, never touching the reference backend's offscreen framebuffer.
private final class SurfaceBackend: RenderPipelineBackend {
  let counters: SurfaceCounters
  let raster = SerenaGPUBackend(width: 32, height: 24, preferNativeWebGPU: false)
  init(_ counters: SurfaceCounters) { self.counters = counters }
  var adapterInfo: WebGPUAdapterInfo { .softwareReference }
  var activeAdapterInfo: WebGPUAdapterInfo? { nil }
  var isUsingHardwareGPU: Bool { true }
  var presentsWithTransaction = false
  var lastFramePlan: GPUFramePlan { .empty }
  var lastSubmitTimings: GPUSubmitTimings { .zero }
  var framebuffer: RGBA8Framebuffer { raster.framebuffer }
  var clearColor: SIMD4<Float> = .zero
  var outlineStore: WindfoilOutlineStore?
  var outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)?
  var effectRegistry: EffectRegistry? {
    get { raster.effectRegistry }
    set { raster.effectRegistry = newValue }
  }
  var validateSwapchainFrames = false
  var glyphPageCount: Int { 0 }
  var imageCount: Int { raster.imageCount }
  func setPackedOutlineTexels(_: [UInt32]) {}
  func setPackedOutlineTexels(_: [SIMD4<UInt32>]) {}
  func setPresentsWithTransaction(_: Bool) {}
  func setPresentsWithTransaction(_: Bool, on _: borrowing GPUSurfaceTarget) {}
  func registerImage(_ image: RGBA8Framebuffer) -> Int { raster.registerImage(image) }
  func replaceImage(at index: Int, _ image: RGBA8Framebuffer) {
    raster.replaceImage(at: index, image)
  }
  func truncateImages(to count: Int) { raster.truncateImages(to: count) }
  func registerGlyphPage(_: GlyphPage) -> Int { 0 }
  func replaceGlyphPage(at _: Int, _: GlyphPage) {}
  func truncateGlyphPages(to _: Int) {}
  func invalidateDamage() { raster.invalidateDamage() }
  func trimGPUResources(hidden: Bool) { counters.value.withLock { $0.hidden = hidden } }

  func createSurfaceTarget(
    descriptor _: NativeSurfaceDescriptor, width: Int, height: Int,
    presentMode: SurfacePresentMode, transparent: Bool
  ) throws(SerenaGPUError) -> GPUSurfaceTarget {
    let handle = SurfaceHandle(counters)
    try handle.configure(
      width: width, height: height, presentMode: presentMode, transparent: transparent)
    return GPUSurfaceTarget(handle: handle, transparent: transparent)
  }

  func submit(
    globals: GlobalsUniform, instances: Span<GPUInstance>, effects: EffectFrame
  ) throws(SerenaGPUError) {
    let fail = counters.value.withLock {
      $0.readbacks += 1
      $0.hidden = false
      return $0.fail
    }
    if fail { throw .deviceError("simulated readback failure") }
    raster.clearColor = clearColor
    try raster.submit(globals: globals, instances: instances, effects: effects)
  }

  func submitWithoutReadback(
    globals: GlobalsUniform, instances: Span<GPUInstance>, effects: EffectFrame
  ) throws(SerenaGPUError) {
    try raster.submitWithoutReadback(
      globals: globals, instances: instances, effects: effects)
  }

  func present(
    to _: borrowing GPUSurfaceTarget, globals _: GlobalsUniform, instances _: Span<GPUInstance>,
    effects _: EffectFrame
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    counters.value.withLock {
      $0.presents += 1
      return $0.status
    }
  }
}
