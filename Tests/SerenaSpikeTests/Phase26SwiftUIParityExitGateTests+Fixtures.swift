import Observation
import SerenaA11y
import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

// MARK: - 1. Counter

struct ParityCounterView: View {
  @State private var count = 0

  var body: some View {
    VStack(alignment: .center, spacing: 12) {
      Text("Count: \(count)")
        .foregroundStyle(.primary)
        .id("counter-label")
      HStack(alignment: .center, spacing: 8) {
        Button("Increment") {
          count += 1
        }
        .id("counter-inc")
        Button("Reset") {
          count = 0
        }
        .id("counter-reset")
      }
    }
    .padding()
    .background(.regularMaterial)
    .cornerRadius(10)
    .id("counter-card")
  }
}

// MARK: - 2. SettingsForm

@AppActor
@Observable
final class ParitySettingsModel {
  var notificationsEnabled = true
  var appearance = "System"
  var fontScale = 14.0
  var retryCount = 3
  var displayName = "Ada"
  var saveCount = 0
}

struct ParitySettingsFormView: View {
  @Bindable var model: ParitySettingsModel

  var body: some View {
    let options = [
      PickerOption(value: "System", label: "System"),
      PickerOption(value: "Light", label: "Light"),
      PickerOption(value: "Dark", label: "Dark"),
    ]
    Form {
      Section("Preferences") {
        Toggle("Notifications", isOn: $model.notificationsEnabled)
          .id("settings-toggle")
        Picker("Appearance", selection: $model.appearance, options: options)
          .pickerStyle(.segmented)
          .id("settings-picker")
        Slider(value: $model.fontScale, in: 10...24, step: 2) {
          Text("Font Size \(Int(model.fontScale))")
        }
        .id("settings-slider")
        Stepper("Retries: \(model.retryCount)", value: $model.retryCount, in: 1...8)
          .id("settings-stepper")
        TextField("Display Name", text: $model.displayName)
          .id("settings-textfield")
      }
      Section("Actions") {
        Button("Save Preferences") {
          model.saveCount += 1
        }
        .buttonStyle(.borderedProminent)
        .id("settings-save")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// MARK: - 3. MasterDetailSplit

struct ParityItem: Identifiable, Sendable, Equatable {
  let id: String
  let name: String
  let region: String
  let latencyMS: Int
}

@AppActor
@Observable
final class ParityMasterDetailModel {
  var selectedID: String? = "alpha"
  var showInspector = false
  var path = NavigationPath()

  let items: [ParityItem] = [
    ParityItem(id: "alpha", name: "Alpha Edge", region: "us-east", latencyMS: 12),
    ParityItem(id: "beta", name: "Beta Core", region: "eu-west", latencyMS: 28),
    ParityItem(id: "gamma", name: "Gamma Mesh", region: "ap-south", latencyMS: 41),
  ]

  var selectedItem: ParityItem {
    items.first { $0.id == selectedID } ?? items[0]
  }
}

struct ParityMasterDetailSplitView: View {
  @Bindable var model: ParityMasterDetailModel

  var body: some View {
    let item = model.selectedItem
    NavigationSplitView(sidebarWidth: 180) {
      List(model.items, selection: $model.selectedID, estimatedRowHeight: 34, spacing: 4) {
        entry in
        Text(entry.name)
          .padding(horizontal: 8, vertical: 6)
          .id("master-row-\(entry.id)")
      }
      .id("master-list")
    } detail: {
      NavigationStack(path: $model.path) {
        VStack(alignment: .leading, spacing: 12) {
          Text(item.name)
            .accessibilityRole(.heading)
            .id("detail-heading")
          Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow {
              Text("Region").gridColumnAlignment(.leading).id("grid-k-region")
              Text(item.region).id("grid-v-region")
            }
            GridRow {
              Text("Latency").gridColumnAlignment(.leading).id("grid-k-latency")
              Text("\(item.latencyMS) ms").id("grid-v-latency")
            }
            Divider()
            GridRow {
              Text("Healthy cluster")
                .gridCellColumns(2)
                .id("grid-summary")
            }
          }
          .id("detail-grid")
          HStack(alignment: .center, spacing: 8) {
            NavigationLink("Inspect Route", value: item.id)
              .id("detail-push-link")
            Button(model.showInspector ? "Hide Inspector" : "Show Inspector") {
              model.showInspector.toggle()
            }
            .id("toggle-inspector-btn")
          }
        }
        .padding(16)
        .navigationTitle("Cluster Detail")
        .navigationDestination(for: String.self) { routeID in
          Text("Route: \(routeID)")
            .padding(16)
            .id("pushed-route-label")
        }
      }
      .inspector(isPresented: $model.showInspector) {
        VStack(alignment: .leading, spacing: 8) {
          Text("Inspector: \(item.name)")
            .id("inspector-title")
          Text("Region \(item.region)")
        }
        .padding(12)
        .inspectorColumnWidth(180)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// MARK: - 4. SearchableTable

@AppActor
@Observable
final class ParitySearchableTableModel {
  var query = ""
  var selectedID: String?
  var sortOrder: [SerenaUI.KeyPathComparator<ParityItem>] = [
    SerenaUI.KeyPathComparator(\.name, order: .forward)
  ]

  let allRows: [ParityItem] = [
    ParityItem(id: "s1", name: "Edge Router", region: "us-east", latencyMS: 9),
    ParityItem(id: "s2", name: "Build Worker", region: "eu-central", latencyMS: 22),
    ParityItem(id: "s3", name: "GPU Sampler", region: "us-west", latencyMS: 14),
  ]

  var filteredRows: [ParityItem] {
    guard !query.isEmpty else { return allRows }
    let needle = query.lowercased()
    return allRows.filter {
      $0.name.lowercased().contains(needle) || $0.region.lowercased().contains(needle)
    }
  }
}

struct ParitySearchableTableView: View {
  @Bindable var model: ParitySearchableTableModel

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 8) {
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .center, spacing: 12) {
            Text("All active services across global regions (\(model.filteredRows.count) rows)")
              .id("vtf-wide")
            Text("Live telemetry synchronized")
          }
          .frame(width: 900)
          Text("Services: \(model.filteredRows.count)")
            .id("vtf-compact")
        }
        .fillCrossAxis()
        .id("table-banner-vtf")

        Table(
          model.filteredRows,
          selection: $model.selectedID,
          sortOrder: $model.sortOrder
        ) {
          TableColumn("Service", value: \.name)
          TableColumn("Region", value: \.region)
        }
        .fillCrossAxis()
        .flexGrow(1)
        .id("services-table")
      }
      .padding(12)
      .navigationTitle("Services")
      .searchable(text: $model.query, prompt: "Filter services")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

// MARK: - 5. PopoverToolbar

@AppActor
@Observable
final class ParityPopoverToolbarModel {
  var showPopover = false
  var showSheet = false
  var timelineTicks = 0
}

private struct ParityPopoverPanel: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Quick Info Popover")
        .id("toolbar-popover-title")
      Button("Dismiss Popover") {
        dismiss()
      }
      .id("toolbar-popover-dismiss")
    }
    .frame(width: 180)
  }
}

private struct ParitySheetPanel: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Details Sheet")
        .accessibilityRole(.heading)
        .id("toolbar-sheet-title")
      Button("Done") {
        dismiss()
      }
      .buttonStyle(.borderedProminent)
      .id("toolbar-sheet-done")
    }
    .frame(width: 240)
  }
}

struct ParityPopoverToolbarView: View {
  @Bindable var model: ParityPopoverToolbarModel
  let startDate: Date
  let imageURL: URL?

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 12) {
        TimelineView(.periodic(from: startDate, by: 0.02)) { context in
          Text("Tick \(Int((context.date.timeIntervalSince(startDate) * 50).rounded()))")
            .id("timeline-readout")
        }
        AsyncImage(url: imageURL) { phase in
          switch phase {
          case .empty:
            Text("Loading image...")
              .id("async-image-empty")
          case .success(let image):
            HStack(alignment: .center, spacing: 8) {
              image
                .resizable()
                .frame(width: 24, height: 24)
                .id("async-image-rendered")
              Text("Image Loaded")
                .id("async-image-success")
            }
          case .failure:
            Text("Image Failed")
              .id("async-image-failure")
          }
        }
      }
      .padding(16)
      .navigationTitle("Workspace")
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Button("Info") {
            model.showPopover = true
          }
          .id("toolbar-info-btn")
          .popover(isPresented: $model.showPopover, arrowEdge: .bottom) {
            ParityPopoverPanel()
          }
        }
        ToolbarSpacer(.flexible)
        ToolbarItem(placement: .confirmationAction) {
          Button("Sheet") {
            model.showSheet = true
          }
          .id("toolbar-sheet-btn")
        }
      }
    }
    .sheet(isPresented: $model.showSheet) {
      ParitySheetPanel()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
