internal import SerenaRuntime

// MARK: - Structural Scenes

/// Structural empty scene producing zero windows or named scenes.
@frozen
public struct EmptyScene: PrimitiveScene, Sendable, Equatable, SceneLowerable {
  @inlinable
  public init() {}

  @AppActor
  package func collectScenes(into _: inout SceneCatalog, context _: SceneEnvironmentContext) {}
}

/// Variadic parameter-pack scene container collecting each child scene in declaration order.
public struct TupleScene<each Child: Scene>: PrimitiveScene, SceneLowerable {
  public var children: (repeat each Child)

  public init(_ children: repeat each Child) {
    self.children = (repeat each children)
  }

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    for child in repeat each children {
      AppSceneCatalog.collect(child, into: &catalog, context: context)
    }
  }
}

/// Structural scene wrapper for `if` statements without an `else` branch.
public struct OptionalScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  public let content: Content?

  public init(_ content: Content?) {
    self.content = content
  }

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    guard let content else { return }
    AppSceneCatalog.collect(content, into: &catalog, context: context)
  }
}

/// Structural scene wrapper for `if / else` and `switch` conditional branches.
public enum ConditionalScene<First: Scene, Second: Scene>: PrimitiveScene, SceneLowerable {
  case first(First)
  case second(Second)

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    switch self {
    case .first(let scene):
      AppSceneCatalog.collect(scene, into: &catalog, context: context)
    case .second(let scene):
      AppSceneCatalog.collect(scene, into: &catalog, context: context)
    }
  }
}
