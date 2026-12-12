import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

@Suite("Phase 24 Wave A: Data Flow, ViewModifier, & Navigation")
struct Phase24DataFlowAndNavTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("EnvironmentValues stays 8 bytes and EnvironmentDependency stays <= 32 bytes")
  func environmentMemoryLayoutBudgets() {
    #expect(MemoryLayout<EnvironmentValues>.size == MemoryLayout<Int>.size)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
  }

  @Test("Type-keyed @Environment(Model.self) tracks instance swaps, optional reads, and shadowing")
  @AppActor
  func typeKeyedEnvironmentObjectsAndInvalidation() async throws {
    let storeA = WorkspaceEnvStore(title: "Alpha")
    let storeB = WorkspaceEnvStore(title: "Beta")
    let innerStore = WorkspaceEnvStore(title: "InnerFixed")
    let tag1 = PlainObservableTag(label: "t1")
    let model = EnvObjectHostModel(store: storeA, optionalTag: tag1)

    let host = await SerenaAppHost.start(
      root: EnvObjectRootView(model: model, innerStore: innerStore),
      width: 320,
      height: 180
    )

    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "env-object-label")?.label == "Alpha|t1|t1")
    #expect(host.semanticTree.node(forKey: "env-shadowed-label")?.label == "InnerFixed")
    #expect(host.evaluationCount(forSubtree: "env-reader-sub") == 1)
    #expect(host.evaluationCount(forSubtree: "env-shadow-sub") == 1)

    model.tick += 1
    _ = await host.commit(at: 0.016)
    #expect(host.evaluationCount(forSubtree: "env-reader-sub") == 1)
    #expect(host.evaluationCount(forSubtree: "env-shadow-sub") == 1)

    storeA.title = "AlphaEdited"
    _ = await host.commit(at: 0.032)
    #expect(host.semanticTree.node(forKey: "env-object-label")?.label == "AlphaEdited|t1|t1")
    #expect(host.evaluationCount(forSubtree: "env-reader-sub") == 2)
    #expect(host.evaluationCount(forSubtree: "env-shadow-sub") == 1)

    model.store = storeB
    _ = await host.commit(at: 0.048)
    #expect(host.semanticTree.node(forKey: "env-object-label")?.label == "Beta|t1|t1")
    #expect(host.evaluationCount(forSubtree: "env-reader-sub") == 3)
    #expect(host.evaluationCount(forSubtree: "env-shadow-sub") == 1)

    model.optionalTag = nil
    _ = await host.commit(at: 0.064)
    #expect(host.semanticTree.node(forKey: "env-object-label")?.label == "Beta|none|none")
    #expect(host.evaluationCount(forSubtree: "env-reader-sub") == 4)
  }

  @Test("ViewModifier composes cleanly and retains modifier-owned @State across parent rebuilds")
  @AppActor
  func viewModifierCompositionAndStateRetention() async throws {
    let model = ModifierHostModel()
    let host = await SerenaAppHost.start(
      root: ModifierHostView(model: model),
      width: 300,
      height: 180
    )

    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "mod-state-label")?.label == "card:0")
    #expect(host.semanticTree.node(forKey: "mod-inner")?.label == "Inner")

    #expect(await host.invokeSemanticAction(.press, on: "mod-bump-btn") == true)
    _ = await host.commit(at: 0.016)
    #expect(host.semanticTree.node(forKey: "mod-state-label")?.label == "card:1")

    model.tick += 1
    _ = await host.commit(at: 0.032)
    #expect(host.semanticTree.node(forKey: "mod-state-label")?.label == "card:1")
    #expect(host.semanticTree.node(forKey: "mod-tick")?.label == "tick:1")
  }

  @Test("NavigationPath supports heterogeneous routes, count/isEmpty, and safe removeLast")
  func navigationPathValueSemantics() {
    var path = NavigationPath()
    #expect(path.isEmpty && path.count == 0)
    path.removeLast(3)
    #expect(path.isEmpty)

    path.append(NavItem(id: 1, name: "One"))
    path.append("settings")
    path.append(42)
    #expect(path.count == 3 && !path.isEmpty)

    let copy = path
    #expect(copy == path)
    path.removeLast()
    #expect(path.count == 2 && copy != path)
    path.removeLast(10)
    #expect(path.isEmpty)
  }

  @Test("NavigationStack pushes value & direct links, retains root @State, pops via Back & dismiss")
  @AppActor
  func navigationStackPushPopDismissAndChromeHooks() async throws {
    let model = NavStackHostModel()
    let host = await SerenaAppHost.start(
      root: NavStackRootView(model: model),
      width: 480,
      height: 320
    )

    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "navigation.title")?.label == "Workspace")
    #expect(host.semanticTree.node(forKey: "navigation.subtitle")?.label == "Overview")
    #expect(host.semanticTree.node(forKey: "navigation.back") == nil)
    #expect(host.semanticTree.node(forKey: "nav-search-slot")?.label == "SearchSlot")
    #expect(await host.invokeSemanticAction(.press, on: "nav-toolbar-add") == true)
    #expect(model.toolbarTapped == true)

    #expect(await host.invokeSemanticAction(.press, on: "nav-root-inc") == true)
    _ = await host.commit(at: 0.016)
    #expect(host.semanticTree.node(forKey: "nav-root-visits")?.label == "visits:1")

    #expect(await host.invokeSemanticAction(.press, on: "nav-link-alpha") == true)
    #expect(model.path.count == 1)
    _ = await host.commit(at: 0.032)
    #expect(host.semanticTree.node(forKey: "nav-detail-text")?.label == "detail:1:Alpha")
    #expect(host.semanticTree.node(forKey: "navigation.title")?.label == "Alpha")
    #expect(host.semanticTree.node(forKey: "navigation.subtitle")?.label == "Item #1")
    #expect(host.semanticTree.node(forKey: "navigation.back") != nil)

    #expect(await host.invokeSemanticAction(.press, on: "nav-link-sub") == true)
    #expect(model.path.count == 2)
    _ = await host.commit(at: 0.048)
    #expect(host.semanticTree.node(forKey: "nav-sub-text")?.label == "sub:S-1")
    #expect(host.semanticTree.node(forKey: "navigation.title")?.label == "S-1")

    #expect(await host.invokeSemanticAction(.press, on: "nav-sub-dismiss") == true)
    #expect(model.path.count == 1)
    _ = await host.commit(at: 0.064)
    #expect(host.semanticTree.node(forKey: "nav-detail-text")?.label == "detail:1:Alpha")

    #expect(await host.invokeSemanticAction(.press, on: "navigation.back") == true)
    #expect(model.path.isEmpty)
    _ = await host.commit(at: 0.080)
    #expect(host.semanticTree.node(forKey: "nav-root-visits")?.label == "visits:1")

    #expect(await host.invokeSemanticAction(.press, on: "nav-link-direct") == true)
    _ = await host.commit(at: 0.096)
    #expect(host.semanticTree.node(forKey: "nav-direct-text")?.label == "direct-screen")
    #expect(await host.invokeSemanticAction(.press, on: "nav-direct-dismiss") == true)
    _ = await host.commit(at: 0.112)
    #expect(host.semanticTree.node(forKey: "nav-root-visits")?.label == "visits:1")
  }

  @Test("NavigationStack bar items inherit active NavigationStackContext and DismissAction")
  @AppActor
  func navigationBarInheritsStackContextAndDismiss() async throws {
    let model = NavStackHostModel()
    let host = await SerenaAppHost.start(
      root: NavStackRootView(model: model),
      width: 480,
      height: 320
    )

    _ = await host.commit(at: 0.0)
    #expect(await host.invokeSemanticAction(.press, on: "nav-link-alpha") == true)
    _ = await host.commit(at: 0.016)
    #expect(model.path.count == 1)

    // Toolbar NavigationLink inside the nav bar pushes level 2 onto the enclosing stack.
    #expect(await host.invokeSemanticAction(.press, on: "nav-bar-push-sub") == true)
    #expect(model.path.count == 2)
    _ = await host.commit(at: 0.032)
    #expect(host.semanticTree.node(forKey: "nav-sub-text")?.label == "sub:BAR-1")

    // Toolbar button reading @Environment(\.dismiss) inside the nav bar pops level 2 -> level 1.
    #expect(await host.invokeSemanticAction(.press, on: "nav-bar-dismiss") == true)
    #expect(model.path.count == 1)
    _ = await host.commit(at: 0.048)
    #expect(host.semanticTree.node(forKey: "nav-detail-text")?.label == "detail:1:Alpha")

    // Toolbar dismiss button pops level 1 -> root cleanly.
    #expect(await host.invokeSemanticAction(.press, on: "nav-bar-dismiss") == true)
    #expect(model.path.isEmpty)
  }

  @Test(
    "NavigationStack with pre-populated Binding<[Element]> resolves destination on first commit"
  )
  @AppActor
  func navigationStackPreloadedTypedArrayResolvesImmediately() async throws {
    let model = NavStackHostModel()
    let host = await SerenaAppHost.start(
      root: PreloadedTypedNavView(model: model),
      width: 400,
      height: 240
    )

    _ = await host.commit(at: 0.0)
    #expect(host.semanticTree.node(forKey: "preloaded-detail")?.label == "preloaded:Preloaded")
    #expect(host.semanticTree.node(forKey: "navigation.title")?.label == "Preloaded")
    #expect(await host.invokeSemanticAction(.press, on: "navigation.back") == true)
    #expect(model.typedRoutes.isEmpty)
  }

  @Test("NavigationSplitView supports 2-column & 3-column layouts and sidebar toggle visibility")
  @AppActor
  func navigationSplitViewTwoAndThreeColumnVisibility() async throws {
    let model = SplitHostModel()
    let twoHost = await SerenaAppHost.start(
      root: TwoColumnSplitDemo(model: model),
      width: 800,
      height: 500
    )

    _ = await twoHost.commit(at: 0.0)
    #expect(twoHost.semanticTree.node(forKey: "split-sidebar-text")?.label == "SidebarPane")
    #expect(twoHost.semanticTree.node(forKey: "split-detail-text")?.label == "DetailPane")

    #expect(await twoHost.invokeSemanticAction(.press, on: "split.sidebar.toggle") == true)
    #expect(model.visibility == .detailOnly)
    _ = await twoHost.commit(at: 0.016)
    #expect(twoHost.semanticTree.node(forKey: "split-sidebar-text") == nil)
    #expect(twoHost.semanticTree.node(forKey: "split-detail-text") != nil)

    #expect(await twoHost.invokeSemanticAction(.press, on: "split.sidebar.toggle") == true)
    #expect(model.visibility == .all)
    _ = await twoHost.commit(at: 0.032)
    #expect(twoHost.semanticTree.node(forKey: "split-sidebar-text") != nil)

    let threeHost = await SerenaAppHost.start(
      root: ThreeColumnSplitDemo(model: model),
      width: 960,
      height: 500
    )
    _ = await threeHost.commit(at: 0.0)
    #expect(threeHost.semanticTree.node(forKey: "split3-sidebar-text") != nil)
    #expect(threeHost.semanticTree.node(forKey: "split3-content-text") != nil)
    #expect(threeHost.semanticTree.node(forKey: "split3-detail-text") != nil)

    model.threeColVisibility = .doubleColumn
    _ = await threeHost.commit(at: 0.016)
    #expect(threeHost.semanticTree.node(forKey: "split3-sidebar-text") == nil)
    #expect(threeHost.semanticTree.node(forKey: "split3-content-text") != nil)
    #expect(threeHost.semanticTree.node(forKey: "split3-detail-text") != nil)

    model.threeColVisibility = .detailOnly
    _ = await threeHost.commit(at: 0.032)
    #expect(threeHost.semanticTree.node(forKey: "split3-content-text") == nil)
    #expect(threeHost.semanticTree.node(forKey: "split3-detail-text") != nil)
  }

  @Test("TabView advances across 3+ enabled tabs on repeated ArrowRight/ArrowLeft presses")
  @AppActor
  func tabViewRepeatedArrowNavigationStepsAndWraps() async throws {
    let model = MultiStepTabModel()
    let host = await SerenaAppHost.start(
      root: MultiStepTabView(model: model),
      width: 480,
      height: 220
    )

    _ = await host.commit(at: 0.0)
    #expect(model.selected == .alpha)
    #expect(await host.invokeSemanticAction(.focus, on: "step-tab-0") == true)

    // Repeated ArrowRight advances alpha -> beta -> gamma (skipping disabled) -> alpha.
    try await host.dispatch(
      .key(KeyEvent(code: .arrowRight, isDown: true, timestamp: 0.01)),
      at: 0.01
    )
    #expect(model.selected == .beta)
    _ = await host.commit(at: 0.02)
    #expect(host.semanticTree.node(forKey: "step-page-beta")?.label == "BetaPage")

    try await host.dispatch(
      .key(KeyEvent(code: .arrowRight, isDown: true, timestamp: 0.03)),
      at: 0.03
    )
    #expect(model.selected == .gamma)
    _ = await host.commit(at: 0.04)
    #expect(host.semanticTree.node(forKey: "step-page-gamma")?.label == "GammaPage")

    try await host.dispatch(
      .key(KeyEvent(code: .arrowRight, isDown: true, timestamp: 0.05)),
      at: 0.05
    )
    #expect(model.selected == .alpha)
    _ = await host.commit(at: 0.06)

    // Repeated ArrowLeft wraps backwards alpha -> gamma -> beta -> alpha (including rapid presses).
    try await host.dispatch(
      .key(KeyEvent(code: .arrowLeft, isDown: true, timestamp: 0.07)),
      at: 0.07
    )
    #expect(model.selected == .gamma)
    _ = await host.commit(at: 0.08)

    try await host.dispatch(
      .key(KeyEvent(code: .arrowLeft, isDown: true, timestamp: 0.09)),
      at: 0.09
    )
    #expect(model.selected == .beta)
    try await host.dispatch(
      .key(KeyEvent(code: .arrowLeft, isDown: true, timestamp: 0.10)),
      at: 0.10
    )
    #expect(model.selected == .alpha)
  }
}
