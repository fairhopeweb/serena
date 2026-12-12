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
package actor RenderActor {
  package static let shared = RenderActor()

  private let executor = DedicatedThreadExecutor(name: "serena.render")

  package nonisolated var unownedExecutor: UnownedSerialExecutor {
    unsafe executor.asUnownedSerialExecutor()
  }

  /// Numeric OS thread ID of the dedicated render thread (lock-free once started).
  package nonisolated var renderThreadID: UInt64 {
    executor.workerThreadID
  }
}
