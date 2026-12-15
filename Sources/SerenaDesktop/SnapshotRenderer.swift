private import SerenaCore
private import SerenaGPU
public import SerenaRender
private import SerenaRuntime
public import SerenaUI

/// Captures a view in a transparent offscreen viewport. The size is in logical points.
/// Captures share the process font catalog and Metal pipeline cache. A capture's textures,
/// scene state and buffer allocations are private to that request.
@UIActor
public final class SnapshotRenderer {
  private static let shared = SnapshotRenderer()
  package private(set) var lastOwnerID: UInt64?
  package private(set) var lastMetalPipelineCacheID: ObjectIdentifier?

  public init() {}

  /// Captures with the process snapshot renderer.
  public static func capture<Content: View>(
    view: Content, size: SIMD2<Float>, scale: Float = 1,
    environment: EnvironmentValues = .init()
  ) async throws -> RGBA8Framebuffer {
    try await shared.capture(view: view, size: size, scale: scale, environment: environment)
  }

  /// Renders the view once at the given scale, with the supplied root environment.
  /// The viewport overrides the environment's viewport size. Fractional pixels round down.
  public func capture<Content: View>(
    view: Content, size: SIMD2<Float>, scale: Float = 1,
    environment: EnvironmentValues = .init()
  ) async throws -> RGBA8Framebuffer {
    let pixels = size * scale
    guard (0.25...16).contains(scale), (1...8_192).contains(pixels.x),
      (1...8_192).contains(pixels.y)
    else { throw SerenaGPUError.invalidViewport(width: pixels.x, height: pixels.y) }
    try Task.checkCancellation()
    let pass = await SnapshotPass(pixels: pixels, reducedMotion: environment.reducedMotion)
    let session = AppSession(pipeline: pass.pipeline, clearColor: .clear)
    let host = SerenaAppHost(
      root: view, session: session, viewport: size, scale: scale, transparent: true
    )
    host.applySceneEnvironment { $0 = environment }
    lastOwnerID = pass.owner
    lastMetalPipelineCacheID = pass.cacheID
    return try await pass.render(host.snapshotCommit())
  }
}

@RenderActor
private final class SnapshotPass {
  nonisolated let pipeline: RenderPipeline
  nonisolated let owner: UInt64?
  nonisolated let cacheID: ObjectIdentifier?

  init(pixels: SIMD2<Float>, reducedMotion: Bool) {
    let width = Int(pixels.x)
    let height = Int(pixels.y)
    let backend = SerenaGPUBackend(width: width, height: height, clearColor: .zero)
    owner = backend.gpuResourceOwnerID
    cacheID = backend.metalPipelineCacheID
    pipeline = RenderPipeline(
      width: width, height: height, clearColor: .clear,
      reducedMotion: reducedMotion, backend: backend
    )
  }

  func render(_ commit: consuming SceneCommit) throws -> RGBA8Framebuffer {
    defer { pipeline.closeWindowResources() }
    try Task.checkCancellation()
    pipeline.apply(commit)
    _ = try pipeline.renderFrame(at: 0)
    return try pipeline.captureFramebuffer()
  }
}
