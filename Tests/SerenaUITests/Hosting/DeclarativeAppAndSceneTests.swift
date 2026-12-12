import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Testing

@testable import SerenaUI

// MARK: - Test Helpers for AnyView, SceneBuilder, & Scene Modifiers

private struct SceneBadgeKey: EnvironmentKey {
  static let defaultValue = "none"
}

private struct SceneRoleKey: EnvironmentKey {
  static let defaultValue = "guest"
}

extension EnvironmentValues {
  fileprivate var sceneBadge: String {
    get { self[SceneBadgeKey.self] }
    set { self[SceneBadgeKey.self] = newValue }
  }

  fileprivate var sceneRole: String {
    get { self[SceneRoleKey.self] }
    set { self[SceneRoleKey.self] = newValue }
  }
}

private struct StatefulCounterA: View {
  let labelPrefix: String
  @State private var count = 0

  var body: some View {
    VStack(spacing: 4) {
      ObservedSubtree(id: "anyview-counter") {
        Text("\(labelPrefix):\(count)")
          .id("counter-label")
      }
      Button("Inc A") {
        count += 1
      }
      .id("counter-inc")
    }
  }
}

private struct StatefulCounterB: View {
  let labelPrefix: String
  @State private var count = 0

  var body: some View {
    VStack(spacing: 4) {
      ObservedSubtree(id: "anyview-counter") {
        Text("\(labelPrefix):\(count)")
          .id("counter-label")
      }
      Button("Inc B") {
        count += 1
      }
      .id("counter-inc")
    }
  }
}

@AppActor
private struct IsolatedBadgeView: View {
  @Environment(\.sceneBadge) private var badge
  @Environment(\.sceneRole) private var role
  @Environment(\.controlSize) private var controlSize
  @Environment(\.theme) private var theme

  var body: some View {
    let scheme = theme.colorScheme == .dark ? "dark" : "light"
    Text("\(badge)|\(role)|\(controlSize)|\(scheme)")
      .id("env-probe")
  }
}

@AppActor
@Observable
private final class AnyViewHostModel {
  var useVariantB = false
  var tick = 0
}

private struct AnyViewSwitchingRoot: View {
  let model: AnyViewHostModel

  var body: some View {
    VStack(spacing: 4) {
      Text("tick:\(model.tick)").id("tick-label")
      if model.useVariantB {
        AnyView(StatefulCounterB(labelPrefix: "B"))
      } else {
        AnyView(StatefulCounterA(labelPrefix: "A"))
      }
    }
  }
}

private struct AnyViewSameSlotRoot: View {
  let model: AnyViewHostModel

  var body: some View {
    let erased: AnyView =
      model.useVariantB
      ? AnyView(StatefulCounterB(labelPrefix: "B"))
      : AnyView(StatefulCounterA(labelPrefix: "A"))
    return VStack(spacing: 4) {
      Text("tick:\(model.tick)").id("tick-label")
      erased
    }
  }
}

private struct CompositeToolsScene: Scene {
  var body: some Scene {
    Window("Inspector", id: "inspector", width: 420, height: 640) {
      Text("Inspector")
    }
    NamedScene("tools-preview", description: "Tooling preview") {
      Text("Preview")
    }
  }
}

private struct RecursiveGuardedScene: Scene {
  var body: some Scene {
    RecursiveGuardedScene()
  }
}

private struct EmptyTestApp: App {
  var body: some Scene {}
}

private struct SingleSceneApp: App {
  var body: some Scene {
    Window("Solo", id: "solo", width: 640, height: 480) {
      Text("Solo")
    }
  }
}

private struct FiveScenePackApp: App {
  var body: some Scene {
    Window("One", id: "w1") { Text("1") }
    WindowGroup("Two", id: "w2") { Text("2") }
    NamedScene("three", description: "Scene 3") { Text("3") }
    NamedScene("four") { Text("4") }
    CompositeToolsScene()
  }
}

private struct ConditionalSceneApp: App {
  let includeOptional: Bool
  let pickPrimary: Bool

  init() {
    self.includeOptional = true
    self.pickPrimary = true
  }

  init(includeOptional: Bool, pickPrimary: Bool) {
    self.includeOptional = includeOptional
    self.pickPrimary = pickPrimary
  }

  var body: some Scene {
    if includeOptional {
      Window("Optional", id: "opt") { Text("Opt") }
    }
    if pickPrimary {
      Window("Primary Branch", id: "branch-a") { Text("A") }
    } else {
      NamedScene("secondary-branch") { Text("B") }
    }
  }
}

private func findSemanticLabel(in tree: SemanticTree, key: String) -> String? {
  for node in tree.nodes.values where node.key == key {
    return node.label
  }
  return nil
}

@Suite("Declarative App, Scene, & AnyView")
struct DeclarativeAppAndSceneTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("AnyView short-circuits double-wrapping and preserves identical NodeID")
  @AppActor
  func anyViewNoDoubleWrapping() async throws {
    let plainOnce = AnyView(Text("Plain"))
    let plainTwice = AnyView(plainOnce)
    #expect(plainOnce.wrappedTypeID == ObjectIdentifier(Text.self))
    #expect(plainTwice.wrappedTypeID == ObjectIdentifier(Text.self))

    let inner = Text("Hello").id("greeting")
    let once = AnyView(inner)
    let twice = AnyView(once)
    #expect(once.wrappedTypeID == ObjectIdentifier(type(of: inner)))
    #expect(twice.wrappedTypeID == once.wrappedTypeID)

    let hostA = await SerenaAppHost.start(root: once, width: 200, height: 100)
    let hostB = await SerenaAppHost.start(root: twice, width: 200, height: 100)
    _ = try await hostA.commitAndRender(at: 0.0)
    _ = try await hostB.commitAndRender(at: 0.0)

    let idA = hostA.semanticTree.nodes.values.first(where: { $0.key == "greeting" })?.id
    let idB = hostB.semanticTree.nodes.values.first(where: { $0.key == "greeting" })?.id
    #expect(idA != nil)
    #expect(idA == idB)
  }

  @Test("AnyView preserves @State & ObservedSubtree for same type, resets on type change")
  @AppActor
  func anyViewStatePreservationAndTypeChangeReset() async throws {
    let model = AnyViewHostModel()
    let host = await SerenaAppHost.start(
      root: AnyViewSameSlotRoot(model: model),
      width: 320,
      height: 200
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(findSemanticLabel(in: host.semanticTree, key: "counter-label") == "A:0")

    // Mutate @State inside StatefulCounterA.
    #expect(await host.invokeSemanticAction(.press, on: "counter-inc"))
    _ = try await host.commitAndRender(at: 0.016)
    #expect(findSemanticLabel(in: host.semanticTree, key: "counter-label") == "A:1")

    // Rebuild root with the same concrete wrapped type: @State and ObservedSubtree stay intact.
    let evalsBeforeTick = host.evaluationCount(forSubtree: "anyview-counter")
    model.tick += 1
    _ = try await host.commitAndRender(at: 0.032)
    #expect(findSemanticLabel(in: host.semanticTree, key: "tick-label") == "tick:1")
    #expect(findSemanticLabel(in: host.semanticTree, key: "counter-label") == "A:1")
    #expect(host.evaluationCount(forSubtree: "anyview-counter") == evalsBeforeTick)

    // Switch wrapped concrete type inside the SAME AnyView slot: @State must reset to 0.
    model.useVariantB = true
    _ = try await host.commitAndRender(at: 0.048)
    #expect(findSemanticLabel(in: host.semanticTree, key: "counter-label") == "B:0")

    // Increment B, then switch back to A: A starts fresh at 0 because previous slot was pruned.
    #expect(await host.invokeSemanticAction(.press, on: "counter-inc"))
    _ = try await host.commitAndRender(at: 0.064)
    #expect(findSemanticLabel(in: host.semanticTree, key: "counter-label") == "B:1")

    model.useVariantB = false
    _ = try await host.commitAndRender(at: 0.080)
    #expect(findSemanticLabel(in: host.semanticTree, key: "counter-label") == "A:0")
  }

  @Test("AnyView works with conditional branches and @AppActor-isolated views")
  @AppActor
  func anyViewWithIsolatedView() async throws {
    let model = AnyViewHostModel()
    let host = await SerenaAppHost.start(
      root: AnyViewSwitchingRoot(model: model),
      width: 240,
      height: 160
    )
    _ = try await host.commitAndRender(at: 0.0)
    #expect(findSemanticLabel(in: host.semanticTree, key: "counter-label") == "A:0")

    let isolatedHost = await SerenaAppHost.start(
      root: AnyView(IsolatedBadgeView()),
      width: 240,
      height: 120
    )
    _ = try await isolatedHost.commitAndRender(at: 0.0)
    #expect(
      findSemanticLabel(in: isolatedHost.semanticTree, key: "env-probe")
        == "none|guest|regular|light"
    )
  }

  @Test("SceneBuilder handles 0/1/2/5+ scenes, optional/conditional branches, and composite scenes")
  @AppActor
  func sceneBuilderCatalogExtraction() {
    let empty = AppSceneCatalog.resolve(EmptyTestApp.self)
    #expect(empty.isEmpty)
    #expect(empty.windows.isEmpty)
    #expect(empty.namedScenes.isEmpty)

    let single = AppSceneCatalog.resolve(SingleSceneApp.self)
    #expect(!single.isEmpty)
    #expect(single.windows.count == 1)
    #expect(single.windows[0].title == "Solo")
    #expect(single.windows[0].width == 640)
    #expect(single.windows[0].height == 480)
    #expect(!single.windows[0].isGroup)

    let pack = AppSceneCatalog.resolve(FiveScenePackApp.self)
    #expect(pack.windows.count == 3)
    #expect(pack.windows.map(\.id) == ["w1", "w2", "inspector"])
    #expect(!pack.windows[0].isGroup)
    #expect(pack.windows[1].isGroup)
    #expect(!pack.windows[2].isGroup)
    #expect(pack.namedScenes.map(\.name) == ["three", "four", "tools-preview"])
    #expect(pack.namedScenes[0].description == "Scene 3")

    let condTrue = AppSceneCatalog.resolve(
      ConditionalSceneApp(includeOptional: true, pickPrimary: true)
    )
    #expect(condTrue.windows.map(\.id) == ["opt", "branch-a"])
    #expect(condTrue.namedScenes.isEmpty)

    let condFalse = AppSceneCatalog.resolve(
      ConditionalSceneApp(includeOptional: false, pickPrimary: false)
    )
    #expect(condFalse.windows.isEmpty)
    #expect(condFalse.namedScenes.map(\.name) == ["secondary-branch"])

    // Recursive composite scene terminates cleanly via depth guard.
    let guarded = AppSceneCatalog.resolve(scene: RecursiveGuardedScene())
    #expect(guarded.isEmpty)
  }

  @Test("Scene modifiers obey outer-to-inner precedence for size, theme, scheme, and presentMode")
  @AppActor
  func sceneModifierScopingAndPrecedence() {
    var customAccentTheme = Theme.light
    customAccentTheme.palette.canvas = .srgb(red: 0.2, green: 0.3, blue: 0.4)

    let catalog = Self.makeScopedModifierCatalog(customTheme: customAccentTheme)
    #expect(catalog.windows.count == 3)
    #expect(catalog.namedScenes.count == 1)

    let outerWin = catalog.windows[0]
    #expect(outerWin.width == 1_024)
    #expect(outerWin.height == 768)
    #expect(outerWin.presentMode == .mailbox)
    #expect(outerWin.explicitTheme == customAccentTheme)
    #expect(outerWin.colorScheme == nil)
    #expect(outerWin.resolvedTheme() == customAccentTheme)

    let innerWin = catalog.windows[1]
    #expect(innerWin.width == 640)
    #expect(innerWin.height == 480)
    #expect(innerWin.presentMode == .immediate)
    #expect(innerWin.explicitTheme == nil)
    #expect(innerWin.colorScheme == .dark)
    #expect(innerWin.resolvedTheme() == .dark)

    #expect(catalog.windows[2].explicitTheme == customAccentTheme)
    #expect(catalog.windows[2].colorScheme == nil)
    #expect(catalog.windows[2].resolvedTheme() == customAccentTheme)

    let named = catalog.namedScenes[0]
    #expect(named.width == 500)
    #expect(named.height == 300)
    #expect(named.presentMode == .mailbox)
    #expect(named.resolvedTheme() == customAccentTheme)
  }

  @Test("Scene .environment composes outer-then-inner and preserves host viewport")
  @AppActor
  func sceneEnvironmentCompositionOnAppHost() async throws {
    var customAccentTheme = Theme.light
    customAccentTheme.palette.canvas = .srgb(red: 0.2, green: 0.3, blue: 0.4)
    let catalog = Self.makeScopedModifierCatalog(customTheme: customAccentTheme)

    let outerWin = catalog.windows[0]
    let hostOuter = await SerenaAppHost.start(
      root: outerWin.makeRoot(),
      width: 333,
      height: 222,
      theme: outerWin.resolvedTheme()
    )
    hostOuter.applySceneEnvironment(outerWin.applyEnvironment)
    #expect(hostOuter.environment.viewportSize == SIMD2(333, 222))
    _ = try await hostOuter.commitAndRender(at: 0.0)
    #expect(
      findSemanticLabel(in: hostOuter.semanticTree, key: "env-probe")
        == "outer-badge|admin|large|light"
    )

    let innerWin = catalog.windows[1]
    let hostInner = await SerenaAppHost.start(
      root: innerWin.makeRoot(),
      width: 444,
      height: 222,
      theme: innerWin.resolvedTheme()
    )
    hostInner.applySceneEnvironment(innerWin.applyEnvironment)
    #expect(hostInner.environment.viewportSize == SIMD2(444, 222))
    _ = try await hostInner.commitAndRender(at: 0.0)
    #expect(
      findSemanticLabel(in: hostInner.semanticTree, key: "env-probe")
        == "inner-badge|admin|small|dark"
    )
  }

  @AppActor
  private static func makeScopedModifierCatalog(customTheme: Theme) -> SceneCatalog {
    let scene = TupleScene(
      Window("Inherits Outer", id: "outer-win") {
        IsolatedBadgeView()
      },
      Window("Overrides Inner", id: "inner-win") {
        IsolatedBadgeView()
      }
      .defaultSize(width: 640, height: 480)
      .preferredColorScheme(.dark)
      .presentMode(.immediate)
      .environment(\.sceneBadge, "inner-badge")
      .environment(\.controlSize, .small),
      Window("Theme Over Scheme", id: "theme-over-scheme") {
        IsolatedBadgeView()
      }
      .preferredTheme(customTheme)
      .preferredColorScheme(.dark),
      NamedScene("preview-scene") {
        IsolatedBadgeView()
      }
      .defaultSize(width: 500, height: 300)
    )
    .defaultSize(width: 1_024, height: 768)
    .preferredTheme(customTheme)
    .presentMode(.mailbox)
    .environment(\.sceneBadge, "outer-badge")
    .environment(\.sceneRole, "admin")
    .environment(\.controlSize, .large)
    return AppSceneCatalog.resolve(scene: scene)
  }
}
