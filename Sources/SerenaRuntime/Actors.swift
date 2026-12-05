public import SerenaCore
public import SerenaRender

/// Global actor owning application state, `@Observable` view evaluation, layout solving,
/// text shaping, and semantic/accessibility tree updates.
@globalActor
public actor AppActor {
  public static let shared = AppActor()
}

/// Global actor pinned to a dedicated OS render/vsync thread.
///
/// Owns the presented tree, analytic spring tracks, `Live<T>` sampling, 128-byte `GPUInstance`
/// encoding, and GPU command submission — completely isolated from `@AppActor` pauses.
@globalActor
public actor RenderActor {
  public static let shared = RenderActor()

  private let executor = DedicatedThreadExecutor(name: "serena.render")

  public nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }

  /// Numeric OS thread ID of the dedicated render thread (for diagnostics and spike verification).
  public nonisolated var renderThreadID: UInt64 {
    executor.workerThreadID
  }
}

/// Uniquely-owned (`~Copyable`) commit payload transferred from `@AppActor` to `@RenderActor`.
///
/// Backed by Swift 6.4 `UniqueArray<GPUInstance>` (SE-0527), so moving a batch across the actor
/// boundary transfers linear ownership with zero CoW checks, zero ARC traffic, and compile-time
/// prevention of accidental post-commit mutation on `@AppActor`.
public struct CommitBatch: ~Copyable, Sendable {
  public let commitID: UInt64
  public let viewport: SIMD2<Float>
  public var instances: UniqueArray<GPUInstance>
  public let provenance: [SourceProvenance]

  public init(
    commitID: UInt64,
    viewport: SIMD2<Float>,
    instances: consuming UniqueArray<GPUInstance>,
    provenance: [SourceProvenance] = []
  ) {
    self.commitID = commitID
    self.viewport = viewport
    self.instances = instances
    self.provenance = provenance
  }
}

/// Minimal Phase 0 render-side presentation state proving two-actor linear commit transfer
/// and dedicated-thread execution.
@RenderActor
public final class RenderCoordinator {
  public private(set) var lastCommitID: UInt64 = 0
  public private(set) var presentedInstanceCount: Int = 0
  public private(set) var presentedFrames: UInt64 = 0

  public init() {}

  public func apply(_ batch: consuming CommitBatch) -> UInt64 {
    lastCommitID = batch.commitID
    presentedInstanceCount = batch.instances.count
    presentedFrames &+= 1
    return DedicatedThreadExecutor.currentThreadNumericID()
  }
}
