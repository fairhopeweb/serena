import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import Testing

@testable import SerenaUI

// MARK: - Sheet Fixtures

private struct SheetItem: Identifiable, Sendable, Equatable {
  let id: Int
  let title: String
}

@AppActor
@Observable
private final class SheetHostModel {
  var showBoolSheet = false
  var selectedItem: SheetItem?
  var dismissCount = 0
  var itemDismissCount = 0
  var backgroundTaps = 0
}

private struct SheetInnerContentView: View {
  let title: String
  @State private var counter = 0
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("\(title):\(counter)").id("sheet-inner-label")
      Button("Inc") { counter += 1 }.id("sheet-inner-inc")
      Button("Done") { dismiss() }.id("sheet-inner-dismiss")
    }
  }
}

private struct SheetBoolDemoView: View {
  @Bindable var model: SheetHostModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button("Background") { model.backgroundTaps += 1 }.id("sheet-bg-btn")
      Button("Open") { model.showBoolSheet = true }.id("sheet-open-btn")
    }
    .frame(width: 480, height: 320)
    .id("sheet-root")
    .sheet(
      isPresented: $model.showBoolSheet,
      onDismiss: { model.dismissCount += 1 },
      content: { SheetInnerContentView(title: "Settings") }
    )
  }
}

private struct SheetItemDemoView: View {
  @Bindable var model: SheetHostModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Host").id("sheet-item-host")
    }
    .frame(width: 480, height: 320)
    .id("sheet-item-root")
    .sheet(
      item: $model.selectedItem,
      onDismiss: { model.itemDismissCount += 1 },
      content: { item in SheetInnerContentView(title: item.title) }
    )
  }
}

// MARK: - Popover Fixtures

private struct PopoverItem: Identifiable, Sendable {
  let id: String
  let detail: String
}

@AppActor
@Observable
private final class PopoverHostModel {
  var showPopover = false
  var selectedItem: PopoverItem?
  var anchorX: Float = 40
  var anchorY: Float = 24
  var arrowEdge: Edge? = nil
  var attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds)
  var insideTaps = 0
}

private struct PopoverInnerView: View {
  let title: String
  let onTap: @AppActor () -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).id("popover-title")
      Button("Apply") { onTap() }.id("popover-apply-btn")
      Button("Close") { dismiss() }.id("popover-dismiss-btn")
    }
    .frame(width: 180, height: 96)
  }
}

private struct PopoverDemoView: View {
  @Bindable var model: PopoverHostModel

  var body: some View {
    Box {
      Button("Anchor") { model.showPopover.toggle() }
        .id("pop-anchor")
        .popover(
          isPresented: $model.showPopover,
          attachmentAnchor: model.attachmentAnchor,
          arrowEdge: model.arrowEdge
        ) {
          PopoverInnerView(title: "Filters") { model.insideTaps += 1 }
        }
        .popover(item: $model.selectedItem) { item in
          PopoverInnerView(title: item.detail) { model.insideTaps += 1 }
        }
        .position(.absolute, insets: PositionInsets(top: model.anchorY, left: model.anchorX))
    }
    .frame(width: 440, height: 300)
  }
}

// MARK: - Alert & ConfirmationDialog Fixtures

private struct DeletePayload: Identifiable, Sendable {
  let id: Int
  let name: String
}

@AppActor
@Observable
private final class DialogHostModel {
  var showAlert = false
  var showDefaultAlert = false
  var showPresentingAlert = false
  var presentingData: DeletePayload?
  var itemAlert: DeletePayload?
  var showConfirm = false
  var itemConfirm: DeletePayload?
  var titleVisibility: Visibility = .automatic
  var lastAction = "none"
  var backgroundTaps = 0
}

private struct AlertDemoView: View {
  @Bindable var model: DialogHostModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button("Bg") { model.backgroundTaps += 1 }.id("dialog-bg-btn")
    }
    .frame(width: 480, height: 320)
    .id("dialog-host")
    .alert("Delete File?", isPresented: $model.showAlert) {
      Button("Delete", role: .destructive) { model.lastAction = "deleted" }.id("alert-delete")
      Button("Cancel", role: .cancel) { model.lastAction = "cancelled" }.id("alert-cancel")
    } message: {
      Text("Cannot be undone.").id("alert-message")
    }
    .alert("Saved", isPresented: $model.showDefaultAlert)
    .alert(
      "Remove Item",
      isPresented: $model.showPresentingAlert,
      presenting: model.presentingData
    ) { payload in
      Button("Confirm \(payload.name)") { model.lastAction = "present:\(payload.name)" }
        .id("alert-present-confirm")
    } message: { payload in
      Text("Removing \(payload.name)").id("alert-present-msg")
    }
    .alert("Item Alert", item: $model.itemAlert) { item in
      Button("Purge") { model.lastAction = "item:\(item.id)" }.id("alert-item-purge")
    } message: { item in
      Text("Target \(item.name)").id("alert-item-msg")
    }
  }
}

private struct ConfirmationDemoView: View {
  @Bindable var model: DialogHostModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button("Bg") { model.backgroundTaps += 1 }.id("confirm-bg-btn")
    }
    .frame(width: 480, height: 320)
    .id("confirm-host")
    .confirmationDialog(
      "Choose Export",
      isPresented: $model.showConfirm,
      titleVisibility: model.titleVisibility
    ) {
      Button("Export JSON") { model.lastAction = "json" }.id("confirm-json")
      Button("Delete Draft", role: .destructive) { model.lastAction = "drop" }.id("confirm-drop")
    } message: {
      Text("Pick a format.").id("confirm-msg")
    }
    .confirmationDialog("Item Action", item: $model.itemConfirm) { item in
      Button("Archive \(item.name)") { model.lastAction = "archive:\(item.id)" }
        .id("confirm-item-archive")
    }
  }
}

// MARK: - Tests

@Suite("Phase 24B Presentations (Sheet, Popover, Alert, ConfirmationDialog)")
struct Phase24PresentationsTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Sheet traps modal focus, dismisses all ways, and fires onDismiss once")
  @AppActor
  func sheetLifecycleFocusAndExactOnceOnDismiss() async throws {
    let model = SheetHostModel()
    let host = await SerenaAppHost.start(
      root: SheetBoolDemoView(model: model),
      width: 480,
      height: 320
    )

    _ = try await host.commitAndRender(at: 0.0)
    #expect(model.dismissCount == 0)
    #expect(host.semanticTree.node(forKey: "sheet-root.sheet") == nil)

    // 1. Present & verify modal focus trapping + @Environment(\.dismiss).
    model.showBoolSheet = true
    _ = try await host.commitAndRender(at: 0.016)
    let modalNode = try #require(host.semanticTree.node(forKey: "sheet-root.sheet"))
    #expect(modalNode.role == .dialog)
    #expect(modalNode.states.contains(.modal))
    #expect(await host.invokeSemanticAction(.press, on: "sheet-bg-btn") == false)
    #expect(model.backgroundTaps == 0)

    #expect(await host.invokeSemanticAction(.press, on: "sheet-inner-dismiss") == true)
    #expect(model.showBoolSheet == false)
    _ = try await host.commitAndRender(at: 0.032)
    _ = try await host.commitAndRender(at: 0.048)
    #expect(model.dismissCount == 1)
    #expect(host.semanticTree.node(forKey: "sheet-root.sheet") == nil)

    // 2. Re-present & dismiss via Escape even without explicit focus inside sheet.
    model.showBoolSheet = true
    _ = try await host.commitAndRender(at: 0.064)
    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.08)), at: 0.08)
    #expect(model.showBoolSheet == false)
    _ = try await host.commitAndRender(at: 0.096)
    #expect(model.dismissCount == 2)

    // 3. Re-present & dismiss via backdrop scrim tap (pointer down + up must still fire once).
    model.showBoolSheet = true
    _ = try await host.commitAndRender(at: 0.112)
    let corner = SIMD2<Float>(4, 4)
    try await host.dispatch(
      .pointer(PointerEvent(position: corner, button: .primary, phase: .down, timestamp: 0.12)),
      at: 0.12
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: corner, button: .primary, phase: .up, timestamp: 0.13)),
      at: 0.13
    )
    #expect(model.showBoolSheet == false)
    _ = try await host.commitAndRender(at: 0.14)
    #expect(model.dismissCount == 3)

    // 4. Re-present & dismiss programmatically -> fires onDismiss once on commit.
    model.showBoolSheet = true
    _ = try await host.commitAndRender(at: 0.16)
    model.showBoolSheet = false
    _ = try await host.commitAndRender(at: 0.18)
    _ = try await host.commitAndRender(at: 0.20)
    #expect(model.dismissCount == 4)
  }

  @Test("Sheet item binding resets state on swap and fires onDismiss once")
  @AppActor
  func sheetItemBindingAndIdentityReset() async throws {
    let model = SheetHostModel()
    let host = await SerenaAppHost.start(
      root: SheetItemDemoView(model: model),
      width: 480,
      height: 320
    )

    _ = try await host.commitAndRender(at: 0.0)
    model.selectedItem = SheetItem(id: 1, title: "Alpha")
    _ = try await host.commitAndRender(at: 0.016)
    #expect(await host.invokeSemanticAction(.press, on: "sheet-inner-inc") == true)
    _ = try await host.commitAndRender(at: 0.032)
    #expect(host.semanticTree.node(forKey: "sheet-inner-label")?.label == "Alpha:1")

    // Swap directly to Item(id: 2) -> counter resets cleanly, onDismiss does NOT fire.
    model.selectedItem = SheetItem(id: 2, title: "Beta")
    _ = try await host.commitAndRender(at: 0.048)
    #expect(host.semanticTree.node(forKey: "sheet-inner-label")?.label == "Beta:0")
    #expect(model.itemDismissCount == 0)

    // Dismiss via @Environment(\.dismiss) -> clears item & fires onDismiss once.
    #expect(await host.invokeSemanticAction(.press, on: "sheet-inner-dismiss") == true)
    #expect(model.selectedItem == nil)
    _ = try await host.commitAndRender(at: 0.064)
    #expect(model.itemDismissCount == 1)
  }

  @Test("Popover auto-anchors to LayoutRect, flips near edges, and dismisses")
  @AppActor
  func popoverAutoAnchoringFlipAndDismissal() async throws {
    let model = PopoverHostModel()
    let host = await SerenaAppHost.start(
      root: PopoverDemoView(model: model),
      width: 440,
      height: 300
    )

    _ = try await host.commitAndRender(at: 0.0)
    let anchorRect = try #require(host.layoutRect(forKey: "pop-anchor"))
    #expect(anchorRect.width > 0 && anchorRect.height > 0)

    // Open below anchor.
    model.showPopover = true
    _ = try await host.commitAndRender(at: 0.016)
    let panelRect = try #require(host.layoutRect(forKey: "pop-anchor.popover"))
    #expect(panelRect.y >= anchorRect.y + anchorRect.height)
    #expect(panelRect.x >= 8 && panelRect.x + panelRect.width <= 440 - 8 + 1)

    // Clicking Apply inside popover executes action without dismissing via backdrop.
    let applyRect = try #require(host.layoutRect(forKey: "popover-apply-btn"))
    let applyPt = SIMD2<Float>(applyRect.x + 8, applyRect.y + applyRect.height * 0.5)
    try await host.dispatch(
      .pointer(PointerEvent(position: applyPt, button: .primary, phase: .down, timestamp: 0.03)),
      at: 0.03
    )
    try await host.dispatch(
      .pointer(PointerEvent(position: applyPt, button: .primary, phase: .up, timestamp: 0.04)),
      at: 0.04
    )
    #expect(model.insideTaps == 1)
    #expect(model.showPopover == true)

    // Outside click dismisses popover.
    let outsidePt = SIMD2<Float>(420, 280)
    try await host.dispatch(
      .pointer(PointerEvent(position: outsidePt, button: .primary, phase: .down, timestamp: 0.05)),
      at: 0.05
    )
    #expect(model.showPopover == false)
    _ = try await host.commitAndRender(at: 0.06)
    #expect(host.semanticTree.node(forKey: "pop-anchor.popover") == nil)

    // Move anchor near bottom edge -> AnchorGeometry flips popover above anchor.
    model.anchorY = 256
    _ = try await host.commitAndRender(at: 0.08)
    let lowAnchor = try #require(host.layoutRect(forKey: "pop-anchor"))
    model.showPopover = true
    _ = try await host.commitAndRender(at: 0.10)
    let flippedRect = try #require(host.layoutRect(forKey: "pop-anchor.popover"))
    #expect(flippedRect.y + flippedRect.height <= lowAnchor.y + 1.0)

    // Escape dismisses popover.
    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.12)), at: 0.12)
    #expect(model.showPopover == false)
  }

  @Test("Popover supports item binding, point anchor, sub-rect anchor, and arrowEdge")
  @AppActor
  func popoverItemPointAndSubRectAnchors() async throws {
    let model = PopoverHostModel()
    let host = await SerenaAppHost.start(
      root: PopoverDemoView(model: model),
      width: 440,
      height: 300
    )
    _ = try await host.commitAndRender(at: 0.0)

    // Item-backed popover + @Environment(\.dismiss).
    model.selectedItem = PopoverItem(id: "p1", detail: "Inspect P1")
    _ = try await host.commitAndRender(at: 0.02)
    #expect(host.semanticTree.node(forKey: "popover-title")?.label == "Inspect P1")
    #expect(await host.invokeSemanticAction(.press, on: "popover-dismiss-btn") == true)
    #expect(model.selectedItem == nil)

    // .point(.trailing) + arrowEdge: .trailing positions popover to the right of anchor.
    model.anchorX = 24
    model.anchorY = 80
    model.attachmentAnchor = .point(.trailing)
    model.arrowEdge = .trailing
    _ = try await host.commitAndRender(at: 0.04)
    let leftAnchor = try #require(host.layoutRect(forKey: "pop-anchor"))
    model.showPopover = true
    _ = try await host.commitAndRender(at: 0.06)
    let trailingPop = try #require(host.layoutRect(forKey: "pop-anchor.popover"))
    #expect(trailingPop.x >= leftAnchor.x + leftAnchor.width)

    // .rect(.rect(...)) sub-rect anchor resolves relative to anchor bounds.
    model.attachmentAnchor = .rect(.rect(LayoutRect(x: 10, y: 10, width: 20, height: 20)))
    model.arrowEdge = .bottom
    _ = try await host.commitAndRender(at: 0.08)
    let subRectPop = try #require(host.layoutRect(forKey: "pop-anchor.popover"))
    #expect(subRectPop.y >= leftAnchor.y + 30)
  }

  @Test("Alert supports isPresented, default OK, presenting:, item:, and auto-dismiss")
  @AppActor
  func alertVariantsAutoDismissAndModalTrap() async throws {
    let model = DialogHostModel()
    let host = await SerenaAppHost.start(
      root: AlertDemoView(model: model),
      width: 480,
      height: 320
    )

    _ = try await host.commitAndRender(at: 0.0)
    model.showAlert = true
    _ = try await host.commitAndRender(at: 0.016)
    let alertNode = try #require(host.semanticTree.node(forKey: "dialog-host.alert"))
    #expect(alertNode.role == .dialog && alertNode.states.contains(.modal))
    #expect(alertNode.liveRegion == .assertive)
    #expect(host.semanticTree.node(forKey: "alert-message")?.label == "Cannot be undone.")
    #expect(await host.invokeSemanticAction(.press, on: "dialog-bg-btn") == false)

    // Backdrop click does NOT dismiss strict modal alert.
    try await host.dispatch(
      .pointer(
        PointerEvent(position: SIMD2<Float>(4, 4), button: .primary, phase: .down, timestamp: 0.02)
      ),
      at: 0.02
    )
    #expect(model.showAlert == true)

    // Pressing Delete button invokes action AND auto-dismisses alert.
    #expect(await host.invokeSemanticAction(.press, on: "alert-delete") == true)
    #expect(model.lastAction == "deleted")
    #expect(model.showAlert == false)
    _ = try await host.commitAndRender(at: 0.04)

    // Default OK overload + Escape dismissal.
    model.showDefaultAlert = true
    _ = try await host.commitAndRender(at: 0.06)
    #expect(host.semanticTree.node(forKey: "dialog-host.alert.title")?.label == "Saved")
    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.07)), at: 0.07)
    #expect(model.showDefaultAlert == false)

    // presenting: nil does NOT show alert; non-nil shows payload and auto-dismisses on press.
    model.showPresentingAlert = true
    model.presentingData = nil
    _ = try await host.commitAndRender(at: 0.08)
    #expect(host.semanticTree.node(forKey: "alert-present-confirm") == nil)
    model.presentingData = DeletePayload(id: 7, name: "Report.pdf")
    _ = try await host.commitAndRender(at: 0.10)
    #expect(host.semanticTree.node(forKey: "alert-present-msg")?.label == "Removing Report.pdf")
    #expect(await host.invokeSemanticAction(.press, on: "alert-present-confirm") == true)
    #expect(model.lastAction == "present:Report.pdf")
    #expect(model.showPresentingAlert == false)

    // item: binding overload.
    model.itemAlert = DeletePayload(id: 99, name: "Cache")
    _ = try await host.commitAndRender(at: 0.12)
    #expect(host.semanticTree.node(forKey: "alert-item-msg")?.label == "Target Cache")
    #expect(await host.invokeSemanticAction(.press, on: "alert-item-purge") == true)
    #expect(model.lastAction == "item:99")
    #expect(model.itemAlert == nil)
  }

  @Test("ConfirmationDialog honors titleVisibility, item binding, and dismissal")
  @AppActor
  func confirmationDialogVariantsAndTitleVisibility() async throws {
    let model = DialogHostModel()
    let host = await SerenaAppHost.start(
      root: ConfirmationDemoView(model: model),
      width: 480,
      height: 320
    )

    model.showConfirm = true
    model.titleVisibility = .visible
    _ = try await host.commitAndRender(at: 0.0)
    let titleKey = "confirm-host.confirmationDialog.title"
    #expect(host.semanticTree.node(forKey: titleKey)?.label == "Choose Export")
    #expect(await host.invokeSemanticAction(.press, on: "confirm-bg-btn") == false)

    // titleVisibility == .hidden hides visual title heading.
    model.titleVisibility = .hidden
    _ = try await host.commitAndRender(at: 0.016)
    #expect(host.semanticTree.node(forKey: titleKey) == nil)

    // Action button runs handler and auto-dismisses.
    #expect(await host.invokeSemanticAction(.press, on: "confirm-json") == true)
    #expect(model.lastAction == "json")
    #expect(model.showConfirm == false)

    // Backdrop tap dismisses confirmationDialog.
    model.showConfirm = true
    _ = try await host.commitAndRender(at: 0.032)
    try await host.dispatch(
      .pointer(
        PointerEvent(position: SIMD2<Float>(4, 4), button: .primary, phase: .down, timestamp: 0.04)
      ),
      at: 0.04
    )
    #expect(model.showConfirm == false)

    // item: overload + Escape dismissal.
    model.itemConfirm = DeletePayload(id: 42, name: "Draft")
    _ = try await host.commitAndRender(at: 0.06)
    #expect(host.semanticTree.node(forKey: "confirm-item-archive") != nil)
    try await host.dispatch(.key(KeyEvent(code: .escape, isDown: true, timestamp: 0.07)), at: 0.07)
    #expect(model.itemConfirm == nil)
  }
}
