private import SerenaGPU
private import SerenaRuntime
public import SerenaUI

/// Drives commits and offscreen frames independently, without reading back pixels.
///
/// Use `HeadlessSession` for input, snapshots, and virtual-clock stepping. This driver lets a
/// separate task sample the most recently committed scene while the app actor is busy.
public struct HeadlessRenderDriver<Root: View>: Sendable {
  private let host: SerenaAppHost<Root>
  private let pipeline: RenderPipeline

  /// Prepares an empty pipeline. Call `commit(at:)` before rendering the first frame.
  @AppActor
  public init(
    width: Int,
    height: Int,
    scale: Float = 1,
    theme: Theme = .light,
    preferNativeGPU: Bool = false,
    root: () -> Root
  ) async {
    SerenaGPUBackend.registerAsDefaultPipelineBackend()
    let host = await SerenaAppHost.start(
      root: root(), width: width, height: height, scale: scale, theme: theme,
      preferNativeWebGPU: preferNativeGPU
    )
    self.host = host
    self.pipeline = host.pipeline
  }

  /// Number of live layout nodes in the latest app commit.
  @AppActor
  public var liveLayoutNodeCount: Int { host.session.liveLayoutNodeCount }

  /// Identifies the active renderer, including software fallback, without exposing GPU handles.
  public var renderer: (backend: String, isHardware: Bool) {
    get async {
      let summary = await pipeline.profileSummary()
      return (summary.backendKind, summary.isUsingHardwareGPU)
    }
  }

  /// Lowers the view tree and applies its changes without submitting a frame.
  @AppActor
  @discardableResult
  public func commit(at timestamp: Double) async -> UInt64 {
    await host.commit(at: timestamp)
  }

  /// Submits a frame at the given time in seconds without entering the app actor.
  public func render(at timestamp: Double) async throws -> (
    frameIndex: UInt64, instanceCount: Int, activeAnimations: Int, renderThreadID: UInt64
  ) {
    let stats = try await pipeline.renderFrame(at: timestamp, readback: false)
    return (stats.frameIndex, stats.instanceCount, stats.activeAnimations, stats.renderThreadID)
  }
}
