import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime

@testable import SerenaUI

// MARK: - TabView Fixtures

internal enum DemoTab: Hashable, Sendable {
  case inbox
  case disabled
  case updates
}

@AppActor
@Observable
internal final class TabHostModel {
  var selected: DemoTab = .inbox
  var inboxCount: Int = 3
}

internal struct BoundTabDemoView: View {
  @Bindable var model: TabHostModel

  var body: some View {
    TabView(selection: $model.selected) {
      Tab("Inbox", systemImage: "bell", value: DemoTab.inbox) {
        Text("InboxPage").id("tab-page-inbox")
      }
      .badge(model.inboxCount)
      .id("tab-inbox")

      Tab("Locked", systemImage: "gear", value: DemoTab.disabled) {
        Text("LockedPage").id("tab-page-locked")
      }
      .disabled(true)
      .id("tab-locked")

      Tab(value: DemoTab.updates) {
        Text("UpdatesPage").id("tab-page-updates")
      } label: {
        Text("Updates")
      }
      .badge("NEW")
      .id("tab-updates")
    }
    .frame(width: 420, height: 240)
  }
}

internal struct UnboundTabDemoView: View {
  var body: some View {
    TabView {
      Tab("Home", systemImage: "star") {
        Text("HomeBody").id("unbound-home")
      }
      .id("u-tab-0")
      Tab("Files", systemImage: "folder") {
        Text("FilesBody").id("unbound-files")
      }
      .id("u-tab-1")
    }
    .frame(width: 360, height: 200)
  }
}

// MARK: - Structural Container & Menu Fixtures

internal struct TreeItem: Identifiable, Sendable {
  let id: String
  let name: String
  var children: [TreeItem]?
}

@AppActor
@Observable
internal final class StructuralHostModel {
  var isExpanded = false
  var menuResult: String = "none"
  var menuOpenTriggerX: Float = 20
  var menuOpenTriggerY: Float = 20
  var parentTick: Int = 0
}

internal struct FormAndDisclosureView: View {
  @Bindable var model: StructuralHostModel

  var body: some View {
    Form {
      Section("General") {
        Text("Account Row").id("form-row-1")
        DisclosureGroup("Advanced", isExpanded: $model.isExpanded) {
          Text("Hidden Secret").id("disclosure-secret")
        }
        .id("form-disclosure")
      } footer: {
        Text("Settings apply immediately.").id("form-footer")
      }
    }
    .frame(width: 380, height: 260)
  }
}

internal struct OutlineDemoView: View {
  let model: StructuralHostModel
  let items: [TreeItem]

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("tick:\(model.parentTick)").id("outline-tick")
      OutlineGroup(items, children: \.children) { item in
        Text(item.name).id("outline-label-\(item.id)")
      }
    }
    .frame(width: 320, height: 260)
  }
}

internal struct MenuDemoView: View {
  let model: StructuralHostModel

  var body: some View {
    Box {
      Menu("Actions") {
        Button("Copy") { model.menuResult = "copied" }.id("menu-item-copy")
        Divider()
        Button("Delete", role: .destructive) { model.menuResult = "deleted" }
          .id("menu-item-delete")
      }
      .id("actions-menu")
      .position(
        .absolute,
        insets: PositionInsets(top: model.menuOpenTriggerY, left: model.menuOpenTriggerX)
      )
    }
    .frame(width: 400, height: 300)
  }
}

internal struct ClippedMenuDemoView: View {
  let model: StructuralHostModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Box {
        Menu("Clipped") {
          Button("First") { model.menuResult = "first" }.id("clipped-menu-first")
          Button("Second") { model.menuResult = "second" }.id("clipped-menu-second")
        }
        .id("clipped-menu")
      }
      .padding(6)
      .frame(width: 140, height: 48)
      .clipToBounds(true)
      .id("clipped-host-box")
    }
    .frame(width: 400, height: 300)
  }
}

// MARK: - Table & FloatingPoint NaN Fixtures

internal struct ServiceRow: Identifiable, Sendable {
  let id: Int
  let name: String
  let latencyMs: Int
}

internal struct VirtualMillionRows: RandomAccessCollection {
  let startIndex: Int = 0
  let endIndex: Int = 1_000_000

  subscript(position: Int) -> ServiceRow {
    ServiceRow(id: position, name: "svc-\(position)", latencyMs: position % 100)
  }
}

@AppActor
@Observable
internal final class TableHostModel {
  var rows: [ServiceRow] = [
    ServiceRow(id: 1, name: "Charlie", latencyMs: 42),
    ServiceRow(id: 2, name: "Alpha", latencyMs: 120),
    ServiceRow(id: 3, name: "Bravo", latencyMs: 15),
  ]
  var selectedIDs: Set<Int> = []
  var sortOrder: [KeyPathComparator<ServiceRow>] = []
}

internal struct DeclarativeTableDemoView: View {
  @Bindable var model: TableHostModel

  var body: some View {
    Table(model.rows, selection: $model.selectedIDs, sortOrder: $model.sortOrder) {
      TableColumn("Name", value: \.name)
      TableColumn("Latency", sortUsing: KeyPathComparator(\.latencyMs)) { row in
        Text("\(row.latencyMs)ms")
      }
      .width(100)
      .alignment(.trailing)
    }
    .frame(width: 360, height: 220)
  }
}

internal struct MetricRow: Identifiable, Sendable {
  let id: String
  let scoreF: Float
  let scoreD: Double
  let optionalD: Double?
}

@AppActor
@Observable
internal final class MetricTableModel {
  var rows: [MetricRow] = [
    MetricRow(id: "nan1", scoreF: .nan, scoreD: .nan, optionalD: .nan),
    MetricRow(id: "posInf", scoreF: .infinity, scoreD: .infinity, optionalD: .infinity),
    MetricRow(id: "zeroA", scoreF: 0.0, scoreD: 0.0, optionalD: 0.0),
    MetricRow(id: "nilRow", scoreF: 5.0, scoreD: 5.0, optionalD: nil),
    MetricRow(id: "negInf", scoreF: -.infinity, scoreD: -.infinity, optionalD: -.infinity),
    MetricRow(id: "nan2", scoreF: .nan, scoreD: .nan, optionalD: .nan),
    MetricRow(id: "zeroB", scoreF: 0.0, scoreD: 0.0, optionalD: 0.0),
  ]
  var sortOrder: [KeyPathComparator<MetricRow>] = []
}

internal struct FloatTableDemoView: View {
  @Bindable var model: MetricTableModel

  var body: some View {
    Table(model.rows, sortOrder: $model.sortOrder) {
      TableColumn("Float", value: \.scoreF) { row in Text(row.id) }
      TableColumn("Double", value: \.scoreD) { row in Text(row.id) }
    }
    .frame(width: 320, height: 320)
  }
}
