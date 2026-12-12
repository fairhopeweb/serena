import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaRender
import SerenaText
import Testing

@testable import SerenaRuntime

@Suite("Retained glyph edit from layout through hardware upload", .serialized)
struct RetainedGlyphUploadTests {
  private static let rowCount = 128
  private static let editedRow = 64
  private static let viewport = SIMD2<Float>(80, Float(rowCount * 16))

  #if SerenaMetal && (os(macOS) || os(iOS))
    @Test("Native Metal", .enabled(if: RetainedGlyphUploadTests.canRun(.metal)))
    func metal() async throws {
      try await Self.verify(.metal)
    }
  #endif

  #if BundledWGPU && (os(macOS) || os(Linux) || os(Windows))
    @Test("Bundled WebGPU", .enabled(if: RetainedGlyphUploadTests.canRun(.wgpu)))
    func webGPU() async throws {
      try await Self.verify(.wgpu)
    }
  #endif

  static func canRun(_ preference: GPUBackendPreference) -> Bool {
    if GPUTestEnvironment.requiresGPU { return true }
    return (try? makeBackend(preference, width: 1, height: 1)) != nil
  }

  private static func makeBackend(
    _ preference: GPUBackendPreference, width: Int, height: Int
  ) throws -> SerenaGPUBackend {
    // Keep SERENA_WEBGPU_LIB from taking precedence over the bundled library in either path.
    try SerenaConfiguration.withValues([:]) {
      try SerenaGPUBackend(
        width: width, height: height, executionMode: .hardwareOnly, backendPreference: preference)
    }
  }

  @RenderActor
  private static func makePipeline(_ preference: GPUBackendPreference) throws -> RenderPipeline {
    let width = Int(viewport.x)
    let height = Int(viewport.y)
    let backend = try makeBackend(preference, width: width, height: height)
    if preference == .wgpu {
      #expect(backend.adapterInfo.backendKind == .wgpuNative)
      #expect(backend.adapterInfo.libraryPath == WebGPUDynamicLoader.bundledLibrarySentinel)
    } else {
      #expect(backend.adapterInfo.backendKind == .metalNative)
    }
    return RenderPipeline(width: width, height: height, backend: backend)
  }

  private struct Frame: Sendable {
    let instances: [GPUInstance]
    let uploaded: Int
    let pixels: RGBA8Framebuffer
    let picks: [PickResult]
  }

  @RenderActor
  private static func render(_ pipeline: RenderPipeline, at time: Double, forceFull: Bool = false)
    throws -> Frame
  {
    if forceFull { pipeline.backend.invalidateDamage() }
    let stats = try pipeline.renderFrame(at: time)
    let timings = pipeline.lastSubmitTimings
    #expect(pipeline.backend.isUsingHardwareGPU)
    #expect(!timings.wasSkipped)
    #expect(timings.commandBufferCount > 0)
    #expect(timings.drawCallCount > 0)
    let bytes = timings.instanceBytesUploaded
    #expect(stats.stagedBytes == MemoryLayout<GlobalsUniform>.stride + bytes)
    let picks = [editedRow, editedRow + 1].map { row in
      pipeline.pick(at: SIMD2(51, Float(row * 16 + 8)))
    }
    return Frame(
      instances: (0..<stats.instanceCount).map { pipeline.encoder.instanceBuffer[$0] },
      uploaded: bytes, pixels: try pipeline.captureFramebuffer(), picks: picks
    )
  }

  @AppActor
  private static func verify(_ preference: GPUBackendPreference) async throws {
    let local = AppSession(pipeline: try await makePipeline(preference))
    let full = AppSession(pipeline: try await makePipeline(preference))
    let baseline = list(edited: false)
    for session in [local, full] {
      await session.commit(root: baseline, viewport: viewport, at: 0)
    }
    let before = try await render(local.pipeline, at: 0)
    let reference = try await render(full.pipeline, at: 0)
    #expect(before.pixels == reference.pixels)
    #expect(before.instances == reference.instances)
    #expect(before.instances.count >= 1_024)

    let edit = list(edited: true)
    let time = 1.0 / 60
    await local.commit(root: edit, viewport: viewport, at: time)
    full.layoutStore.invalidateAll()
    let commit = full.buildCommit(root: edit, viewport: viewport, at: time)
    await full.pipeline.apply(commit)
    let after = try await render(local.pipeline, at: time)
    let forced = try await render(full.pipeline, at: time, forceFull: true)

    #expect(local.lastCommitKind == .delta)
    #expect(full.lastCommitKind == .full)
    let work = local.lastLayoutStats
    let all = full.lastLayoutStats
    #expect(work.rootSolves == 0 && work.subtreeSolves == 1)
    #expect(all.rootSolves == 1)
    #expect(work.measuredNodes < all.measuredNodes)
    #expect(work.computedNodes < all.computedNodes)
    #expect(work.leafMeasurements == 1 && all.leafMeasurements == rowCount)
    let snapshot = try #require(local.snapshot())
    #expect(snapshot == full.snapshot())
    try #require(snapshot.children.count == rowCount)
    let text = try #require(snapshot.children[editedRow].children.first)
    #expect(text.text == "CHANNEL N" && text.label == text.text)
    #expect(after.picks == forced.picks)
    #expect(after.picks[0].nodeID == text.nodeID)
    #expect(after.picks[0].rect == text.rect)
    #expect(after.picks[1].topHit?.label == "CHANNEL H")
    #expect(after.pixels == forced.pixels)
    #expect(after.pixels != before.pixels)
    #expect(after.instances == forced.instances)
    try checkSubstitution(before: before, after: after, forced: forced)
  }

  private static func checkSubstitution(before: Frame, after: Frame, forced: Frame) throws {
    try #require(before.instances.count == after.instances.count)
    let changed = after.instances.indices.filter { before.instances[$0] != after.instances[$0] }
    try #require(changed.count == 1)
    let index = changed[0]
    #expect(after.picks[0].instanceIndices?.contains(index) == true)
    let glyph = after.instances[index]
    #expect(glyph.params.y == PrimitiveKind.glyph.shaderValue)
    var expected = before.instances[index]
    #expect(glyph.uv != expected.uv)
    expected.uv = glyph.uv
    #expect(glyph == expected)
    let stride = MemoryLayout<GPUInstance>.stride
    #expect(after.uploaded == stride)
    #expect(forced.uploaded == forced.instances.count * stride)
    #expect(after.uploaded < forced.uploaded)
  }

  private static func list(edited: Bool) -> NodeDescriptor {
    // Both glyphs are resident at integral pen positions before the edit. Only the UV changes.
    let style = TextStyle(fontFamily: "JetBrains Mono", fontSize: 10, color: .white)
    let rows = (0..<rowCount).map { index in
      let base = UInt64(index + 1) * 10
      let changed = edited && index == editedRow
      let title = changed ? "CHANNEL N" : "CHANNEL H"
      let text = NodeDescriptor(
        id: NodeID(base + 1), role: "text", label: title,
        style: CompactStyle(height: .points(14)), text: (title, style)
      )
      let marker = NodeDescriptor(
        id: NodeID(base + 2), role: "button", label: "Select",
        style: CompactStyle(width: .points(10), height: .points(10)),
        visual: NodeVisual(background: .blue)
      )
      return NodeDescriptor(
        id: NodeID(base), role: "row",
        style: CompactStyle(
          direction: .row, alignItems: .center, gap: 6,
          width: .points(viewport.x), height: .points(16), flexShrink: 0
        ),
        children: [text, marker], cacheToken: changed ? 2 : 1
      )
    }
    return NodeDescriptor(
      id: 1, role: "list", style: CompactStyle(alignItems: .start, height: .points(viewport.y)),
      visual: NodeVisual(background: .black), children: rows
    )
  }
}
