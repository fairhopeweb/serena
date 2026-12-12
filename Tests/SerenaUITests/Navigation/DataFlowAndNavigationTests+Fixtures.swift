import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime

@testable import SerenaUI

// MARK: - Type-Keyed @Environment Fixtures

@AppActor
@Observable
internal final class WorkspaceEnvStore {
  var title: String
  init(title: String) { self.title = title }
}

@Observable
internal final class PlainObservableTag {
  var label: String
  init(label: String) { self.label = label }
}

@AppActor
@Observable
internal final class EnvObjectHostModel {
  var store: WorkspaceEnvStore
  var optionalTag: PlainObservableTag?
  var tick: Int = 0

  init(store: WorkspaceEnvStore, optionalTag: PlainObservableTag? = nil) {
    self.store = store
    self.optionalTag = optionalTag
  }
}

internal struct EnvObjectReaderView: View {
  @Environment(WorkspaceEnvStore.self) private var store
  @Environment(PlainObservableTag.self) private var optionalTag: PlainObservableTag?
  @Environment(PlainObservableTag?.self) private var shorthandOptionalTag

  var body: some View {
    let optA = optionalTag?.label ?? "none"
    let optB = shorthandOptionalTag?.label ?? "none"
    Text("\(store.title)|\(optA)|\(optB)").id("env-object-label")
  }
}

internal struct EnvObjectShadowedView: View {
  @Environment(WorkspaceEnvStore.self) private var store
  var body: some View { Text(store.title).id("env-shadowed-label") }
}

internal struct EnvObjectRootView: View {
  let model: EnvObjectHostModel
  let innerStore: WorkspaceEnvStore

  var body: some View {
    VStack(spacing: 4) {
      Text("tick:\(model.tick)").id("env-tick")
      ObservedSubtree(id: "env-reader-sub") {
        EnvObjectReaderView()
      }
      ObservedSubtree(id: "env-shadow-sub") {
        EnvObjectShadowedView()
      }
      .environment(innerStore)
    }
    .environment(model.store)
    .environment(model.optionalTag)
  }
}

// MARK: - ViewModifier Fixtures

internal struct StatefulCardModifier: ViewModifier {
  let prefix: String
  @Environment(\.theme) private var theme
  @State private var taps = 0

  func body(content: Content) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("\(prefix):\(taps)").id("mod-state-label")
      Button("BumpMod") { taps += 1 }.id("mod-bump-btn")
      content
    }
    .padding(8)
    .background(theme.palette.surface)
    .cornerRadius(theme.radii.sm)
  }
}

internal struct BorderAccentModifier: ViewModifier {
  @Environment(\.theme) private var theme

  func body(content: Content) -> some View {
    content.border(theme.palette.accent, width: 2)
  }
}

@AppActor
@Observable
internal final class ModifierHostModel {
  var tick: Int = 0
}

internal struct ModifierHostView: View {
  let model: ModifierHostModel

  var body: some View {
    VStack(spacing: 4) {
      Text("tick:\(model.tick)").id("mod-tick")
      Text("Inner").id("mod-inner")
        .modifier(StatefulCardModifier(prefix: "card"))
        .modifier(BorderAccentModifier())
    }
  }
}

// MARK: - NavigationStack & SplitView Fixtures

internal struct NavItem: Hashable, Sendable {
  let id: Int
  let name: String
}

internal struct NavSubItem: Hashable, Sendable {
  let code: String
}

@AppActor
@Observable
internal final class NavStackHostModel {
  var path = NavigationPath()
  var typedRoutes: [NavItem] = [NavItem(id: 9, name: "Preloaded")]
  var toolbarTapped = false
}

internal struct NavBarDismissButton: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Button("BarPop") { dismiss() }.id("nav-bar-dismiss")
  }
}

internal struct NavRootCounterScreen: View {
  @State private var visits = 0
  let model: NavStackHostModel

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("visits:\(visits)").id("nav-root-visits")
      Button("IncVisit") { visits += 1 }.id("nav-root-inc")
      NavigationLink("Open Alpha", value: NavItem(id: 1, name: "Alpha"))
        .id("nav-link-alpha")
      NavigationLink("Open Direct") {
        DirectDestinationView()
      }
      .id("nav-link-direct")
    }
    .navigationTitle("Workspace")
    .navigationSubtitle("Overview")
    .transformPreference(NavigationBarToolbarPreferenceKey.self) { items in
      items.append(
        NavigationBarToolbarItem(id: "add-action", placement: .primaryAction) {
          AnyView(Button("Add") { model.toolbarTapped = true }.id("nav-toolbar-add"))
        }
      )
    }
    .preference(
      key: NavigationBarSearchPreferenceKey.self,
      value: NavigationBarSearchSlot(id: "nav-search") {
        AnyView(Text("SearchSlot").id("nav-search-slot"))
      }
    )
    .navigationDestination(for: NavItem.self) { item in
      NavItemDetailScreen(item: item)
    }
    .navigationDestination(for: NavSubItem.self) { sub in
      NavSubDetailScreen(sub: sub)
    }
  }
}

internal struct NavItemDetailScreen: View {
  let item: NavItem
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("detail:\(item.id):\(item.name)").id("nav-detail-text")
      NavigationLink("Go Sub", value: NavSubItem(code: "S-\(item.id)")).id("nav-link-sub")
      Button("Close") { dismiss() }.id("nav-detail-dismiss")
    }
    .navigationTitle(item.name)
    .navigationSubtitle("Item #\(item.id)")
    .transformPreference(NavigationBarToolbarPreferenceKey.self) { items in
      items.append(
        NavigationBarToolbarItem(id: "bar-push", placement: .primaryAction) {
          AnyView(
            NavigationLink("BarSub", value: NavSubItem(code: "BAR-\(item.id)"))
              .id("nav-bar-push-sub")
          )
        }
      )
      items.append(
        NavigationBarToolbarItem(id: "bar-pop", placement: .cancellationAction) {
          AnyView(NavBarDismissButton())
        }
      )
    }
  }
}

internal struct NavSubDetailScreen: View {
  let sub: NavSubItem
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 4) {
      Text("sub:\(sub.code)").id("nav-sub-text")
      Button("PopSub") { dismiss() }.id("nav-sub-dismiss")
    }
    .navigationTitle(sub.code)
    .transformPreference(NavigationBarToolbarPreferenceKey.self) { items in
      items.append(
        NavigationBarToolbarItem(id: "sub-bar-pop", placement: .cancellationAction) {
          AnyView(NavBarDismissButton())
        }
      )
    }
  }
}

internal struct DirectDestinationView: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 4) {
      Text("direct-screen").id("nav-direct-text")
      Button("DismissDirect") { dismiss() }.id("nav-direct-dismiss")
    }
    .navigationTitle("Direct")
  }
}

internal struct NavStackRootView: View {
  @Bindable var model: NavStackHostModel

  var body: some View {
    NavigationStack(path: $model.path) {
      NavRootCounterScreen(model: model)
    }
    .frame(width: 480, height: 320)
  }
}

internal struct PreloadedTypedNavView: View {
  @Bindable var model: NavStackHostModel

  var body: some View {
    NavigationStack(path: $model.typedRoutes) {
      Text("Root")
        .navigationDestination(for: NavItem.self) { item in
          Text("preloaded:\(item.name)").id("preloaded-detail")
            .navigationTitle(item.name)
        }
    }
    .frame(width: 400, height: 240)
  }
}

@AppActor
@Observable
internal final class SplitHostModel {
  var visibility: NavigationSplitViewVisibility = .all
  var threeColVisibility: NavigationSplitViewVisibility = .all
}

internal struct TwoColumnSplitDemo: View {
  @Bindable var model: SplitHostModel

  var body: some View {
    NavigationSplitView(columnVisibility: $model.visibility) {
      Text("SidebarPane").id("split-sidebar-text")
    } detail: {
      Text("DetailPane").id("split-detail-text")
    }
  }
}

internal struct ThreeColumnSplitDemo: View {
  @Bindable var model: SplitHostModel

  var body: some View {
    NavigationSplitView(columnVisibility: $model.threeColVisibility) {
      Text("Sidebar3").id("split3-sidebar-text")
    } content: {
      Text("Content3").id("split3-content-text")
    } detail: {
      Text("Detail3").id("split3-detail-text")
    }
  }
}

// MARK: - Multi-Tab Arrow Navigation Fixtures

internal enum MultiStepTab: Hashable, Sendable {
  case alpha
  case beta
  case disabled
  case gamma
}

@AppActor
@Observable
internal final class MultiStepTabModel {
  var selected: MultiStepTab = .alpha
}

internal struct MultiStepTabView: View {
  @Bindable var model: MultiStepTabModel

  var body: some View {
    TabView(selection: $model.selected) {
      Tab("Alpha", systemImage: "star", value: MultiStepTab.alpha) {
        Text("AlphaPage").id("step-page-alpha")
      }
      .id("step-tab-0")

      Tab("Beta", systemImage: "folder", value: MultiStepTab.beta) {
        Text("BetaPage").id("step-page-beta")
      }
      .id("step-tab-1")

      Tab("Locked", systemImage: "gear", value: MultiStepTab.disabled) {
        Text("LockedPage").id("step-page-locked")
      }
      .disabled(true)
      .id("step-tab-2")

      Tab("Gamma", systemImage: "bell", value: MultiStepTab.gamma) {
        Text("GammaPage").id("step-page-gamma")
      }
      .id("step-tab-3")
    }
    .frame(width: 480, height: 220)
  }
}
