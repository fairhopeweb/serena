private import SerenaA11y
public import SerenaCore
public import SerenaHost
private import SerenaLayout
public import SerenaRuntime
private import SerenaText
public import SerenaUI

/// Single tab entry displayed inside a `Tabs` strip.
public struct TabItem: Identifiable, Sendable, Equatable, Hashable {
  public let id: String
  public let title: String
  public let badge: String?
  public let isDisabled: Bool

  public init(
    id: String,
    title: String,
    badge: String? = nil,
    isDisabled: Bool = false
  ) {
    self.id = id
    self.title = title
    self.badge = badge
    self.isDisabled = isDisabled
  }
}

/// Horizontal tab strip with `.tabList` / `.tab` semantics, active indicator pill, and `Binding`
/// selection supporting pointer press and Left/Right arrow navigation.
public struct Tabs: View {
  public let items: [TabItem]
  public let selection: Binding<String>
  public let keyPrefix: String?
  public let accessibilityLabel: String
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    items: [TabItem],
    selection: Binding<String>,
    keyPrefix: String? = nil,
    label: String = "Tabs",
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.items = items
    self.selection = selection
    self.keyPrefix = keyPrefix
    self.accessibilityLabel = label
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let prefix = keyPrefix ?? "tabs"
    HStack(alignment: .center, spacing: theme.spacing.xs) {
      ForEach(items) { item in
        tabButton(item: item, theme: theme, prefix: prefix)
      }
    }
    .padding(theme.spacing.xs)
    .background(theme.palette.surfaceSubtle)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .role(.tabList)
    .accessibilityLabel(accessibilityLabel)
  }

  /// Returns the next enabled `TabItem.id` moving by `step` (`+1` right, `-1` left) with
  /// wraparound.
  public static func nextSelectableID(
    in items: [TabItem],
    from currentID: String,
    step: Int
  ) -> String? {
    guard !items.isEmpty else { return nil }
    let delta = step >= 0 ? 1 : -1
    let currentIndex = items.firstIndex { $0.id == currentID }
    let start: Int
    if let currentIndex {
      start = currentIndex
    } else {
      start = delta > 0 ? -1 : items.count
    }
    for offset in 1...items.count {
      let candidate = ((start + offset * delta) % items.count + items.count) % items.count
      if !items[candidate].isDisabled {
        return items[candidate].id
      }
    }
    return nil
  }

  @AppActor
  private func tabButton(item: TabItem, theme: Theme, prefix: String) -> StyledView {
    let isSelected = item.id == selection.wrappedValue
    let textColor: Color =
      if item.isDisabled {
        theme.palette.foregroundSubtle
      } else if isSelected {
        theme.palette.foreground
      } else {
        theme.palette.foregroundMuted
      }
    let pillFill: Color = isSelected ? theme.palette.surfaceElevated : .clear
    let indicatorFill: Color = isSelected ? theme.palette.accent : .clear
    let selectionBinding = selection
    let tabItems = items
    let itemID = item.id

    let base = VStack(alignment: .center, spacing: 3) {
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        Text(item.title)
          .font(theme.typography.callout)
          .fontWeight(isSelected ? .semiBold : .medium)
          .foregroundStyle(textColor)
        if let badgeText = item.badge, !badgeText.isEmpty {
          Badge(badgeText, variant: isSelected ? .accent : .neutral)
        }
      }
      Box()
        .frame(width: .percent(1.0), height: .points(2))
        .background(indicatorFill)
        .cornerRadius(theme.radii.pill)
        .motion(theme.motion.standard)
    }
    .padding(horizontal: theme.spacing.md, vertical: 6)
    .background(pillFill)
    .cornerRadius(theme.radii.sm)
    .motion(theme.motion.standard)
    .role(.tab)
    .accessibilityLabel(item.title)
    .checked(isSelected)
    .disabled(item.isDisabled)
    .focusable(!item.isDisabled)
    .id("\(prefix).tab.\(item.id)")

    if item.isDisabled {
      return base
    }
    return
      base
      .onPress {
        selectionBinding.wrappedValue = itemID
      }
      .onKeyDown { key in
        guard key.isDown else { return false }
        let delta: Int
        switch key.code {
        case .arrowRight: delta = 1
        case .arrowLeft: delta = -1
        default: return false
        }
        guard
          let nextID = Self.nextSelectableID(
            in: tabItems,
            from: selectionBinding.wrappedValue,
            step: delta
          )
        else {
          return false
        }
        selectionBinding.wrappedValue = nextID
        return true
      }
  }
}

/// Axis along which `SplitPane` arranges its primary and secondary panes.
@frozen
public enum SplitOrientation: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case horizontal = 0
  case vertical = 1
}

/// Pure `DragMachine`-backed controller translating pointer drag events into clamped split ratios.
public struct SplitPaneDragController: Sendable, Equatable {
  public var dragState: DragMachine.State = .idle
  public var sequence = AttemptSequence()
  public var dragStartRatio: Float = 0.5
  public let handleNodeID: NodeID

  public init(handleNodeID: NodeID = NodeID(1)) {
    self.handleNodeID = handleNodeID
  }

  /// Processes a pointer event against `currentRatio` and returns the updated clamped ratio if
  /// moved.
  public mutating func handlePointer(
    _ event: PointerEvent,
    currentRatio: Float,
    containerExtent: Float,
    orientation: SplitOrientation,
    minRatio: Float = 0.15,
    maxRatio: Float = 0.85
  ) -> Float? {
    let clampedCurrent = SplitPaneGeometry.clampRatio(
      currentRatio,
      min: minRatio,
      max: maxRatio
    )
    let machineEvent: DragMachine.Event
    switch event.phase {
    case .down:
      if dragState == .idle && event.position.x.isFinite && event.position.y.isFinite {
        dragStartRatio = clampedCurrent
      }
      machineEvent = .pointerDown(
        nodeID: handleNodeID,
        position: event.position,
        button: event.button ?? .primary
      )
    case .moved:
      machineEvent = .pointerMove(position: event.position, threshold: DragMachine.defaultThreshold)
    case .up:
      machineEvent = .pointerUp(position: event.position, button: event.button ?? .primary)
    case .cancelled:
      machineEvent = .cancel
    case .entered, .exited:
      return nil
    }

    let effects = DragMachine.step(
      state: &dragState,
      sequence: &sequence,
      event: machineEvent
    )
    var updated: Float?
    effects.forEachEffect { effect in
      switch effect {
      case .began(_, let origin, let current, _), .moved(_, let origin, let current, _):
        let delta =
          orientation == .horizontal
          ? (Double(current.x) - Double(origin.x))
          : (Double(current.y) - Double(origin.y))
        updated = SplitPaneGeometry.updatedRatio(
          current: dragStartRatio,
          delta: delta,
          containerExtent: containerExtent,
          minRatio: minRatio,
          maxRatio: maxRatio
        )
      case .ended(_, let origin, let final, _):
        let delta =
          orientation == .horizontal
          ? (Double(final.x) - Double(origin.x))
          : (Double(final.y) - Double(origin.y))
        updated = SplitPaneGeometry.updatedRatio(
          current: dragStartRatio,
          delta: delta,
          containerExtent: containerExtent,
          minRatio: minRatio,
          maxRatio: maxRatio
        )
      case .clicked, .cancelled:
        break
      }
    }
    return updated
  }
}

/// Pure clamping and drag-ratio math for `SplitPane`.
public enum SplitPaneGeometry {
  /// Clamps `ratio` safely into `[safeMin, safeMax]` inside `(0.05...0.95)`.
  public static func clampRatio(
    _ ratio: Float,
    min minRatio: Float = 0.15,
    max maxRatio: Float = 0.85
  ) -> Float {
    let loBound = minRatio.isFinite ? min(max(minRatio, 0.05), 0.95) : 0.15
    let hiBound = maxRatio.isFinite ? min(max(maxRatio, 0.05), 0.95) : 0.85
    let lower = min(loBound, hiBound)
    let upper = max(loBound, hiBound)
    let safeRatio = ratio.isFinite ? ratio : (lower + upper) * 0.5
    return min(max(safeRatio, lower), upper)
  }

  /// Applies a point `delta` over `containerExtent` to `current` and clamps to
  /// `[minRatio, maxRatio]`.
  public static func updatedRatio(
    current: Float,
    delta: Float,
    containerExtent: Float,
    minRatio: Float = 0.15,
    maxRatio: Float = 0.85
  ) -> Float {
    Self.updatedRatio(
      current: current,
      delta: Double(delta),
      containerExtent: containerExtent,
      minRatio: minRatio,
      maxRatio: maxRatio
    )
  }

  internal static func updatedRatio(
    current: Float,
    delta: Double,
    containerExtent: Float,
    minRatio: Float,
    maxRatio: Float
  ) -> Float {
    let base = Self.clampRatio(current, min: minRatio, max: maxRatio)
    let extent = Double(containerExtent)
    guard delta.isFinite && extent.isFinite && extent > 1.0 else {
      return base
    }
    let next = Double(base) + delta / extent
    return Self.clampRatio(Float(next), min: minRatio, max: maxRatio)
  }
}

@AppActor
private final class SplitPaneInteractionState {
  var controller = SplitPaneDragController()
  var containerExtent: Float = 0
}

/// Two-pane resizable container respecting a clamped `Binding<Float>` ratio (`minRatio...maxRatio`)
/// with live pointer dragging via `SplitPaneDragController`, press cycling, and arrow-key resizing.
public struct SplitPane<First: View, Second: View>: View {
  public let orientation: SplitOrientation
  public let ratio: Binding<Float>
  public let minRatio: Float
  public let maxRatio: Float
  public let dividerThickness: Float
  public let keyPrefix: String?
  public let provenance: SourceProvenance
  public let first: First
  public let second: Second
  @State private var interaction = SplitPaneInteractionState()
  @Environment(\.theme) private var theme
  @Environment(\.viewportSize) private var viewportSize

  public init(
    orientation: SplitOrientation = .horizontal,
    ratio: Binding<Float>,
    minRatio: Float = 0.15,
    maxRatio: Float = 0.85,
    dividerThickness: Float = 6,
    keyPrefix: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder first: () -> First,
    @ViewBuilder second: () -> Second
  ) {
    self.orientation = orientation
    self.ratio = ratio
    self.minRatio = minRatio
    self.maxRatio = maxRatio
    self.dividerThickness = dividerThickness.isFinite ? max(dividerThickness, 2) : 6
    self.keyPrefix = keyPrefix
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.first = first()
    self.second = second()
  }

  /// Clamped split ratio in `[minRatio, maxRatio]`.
  @AppActor
  public var clampedRatio: Float {
    SplitPaneGeometry.clampRatio(ratio.wrappedValue, min: minRatio, max: maxRatio)
  }

  public var body: some View {
    let prefix = keyPrefix ?? "split"
    let current = clampedRatio
    let firstWeight = current
    let secondWeight = max(1.0 - current, 0.05)
    let isHorizontal = orientation == .horizontal
    let paneW: Dimension = isHorizontal ? .points(0) : .percent(1.0)
    let paneH: Dimension = isHorizontal ? .percent(1.0) : .points(0)
    let state = interaction

    Box {
      Box { first }
        .frame(width: paneW, height: paneH)
        .flexGrow(firstWeight)
        .flexShrink(1)
        .clipToBounds(true)
        .id("\(prefix).first")
      dragHandle(theme: theme, prefix: prefix, currentRatio: current, state: state)
      Box { second }
        .frame(width: paneW, height: paneH)
        .flexGrow(secondWeight)
        .flexShrink(1)
        .clipToBounds(true)
        .id("\(prefix).second")
    }
    .updatingStyle { patch in
      patch.layout.direction = isHorizontal ? .row : .column
      patch.layout.alignItems = .stretch
      patch.assigned.formUnion([.direction, .alignItems])
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .role(.group)
    .accessibilityLabel("Split Pane")
    .onGeometryChange(
      for: Float.self,
      of: { proxy in isHorizontal ? proxy.size.x : proxy.size.y },
      action: { _, extent in state.containerExtent = extent }
    )
  }

  @AppActor
  private func dragHandle(
    theme: Theme,
    prefix: String,
    currentRatio: Float,
    state: SplitPaneInteractionState
  ) -> StyledView {
    let isHorizontal = orientation == .horizontal
    let gripWidth: Float = isHorizontal ? 2 : 28
    let gripHeight: Float = isHorizontal ? 28 : 2
    let pct = Int((currentRatio * 100.0).rounded())
    let ratioBinding = ratio
    let splitOrientation = orientation
    let lo = minRatio
    let hi = maxRatio
    let thickness = dividerThickness
    let fallbackExtent: Float = isHorizontal ? viewportSize.x : viewportSize.y

    return VStack(alignment: .center, spacing: 0, justify: .center) {
      Box()
        .frame(width: gripWidth, height: gripHeight)
        .background(theme.palette.borderStrong)
        .cornerRadius(theme.radii.pill)
    }
    .frame(
      width: isHorizontal ? .points(dividerThickness) : .percent(1.0),
      height: isHorizontal ? .percent(1.0) : .points(dividerThickness)
    )
    .flexShrink(0)
    .background(theme.palette.surfaceSubtle)
    .role(.separator)
    .accessibilityLabel("Resize split pane")
    .accessibilityValue("\(pct)%")
    .focusable(true)
    .cursor(isHorizontal ? .ewResize : .nsResize)
    .id("\(prefix).handle")
    .onPointerEvent { event, _ in
      let rawExtent = state.containerExtent > 1.0 ? state.containerExtent : fallbackExtent
      let availableExtent = max(rawExtent - thickness, 1.0)
      if let updated = state.controller.handlePointer(
        event,
        currentRatio: ratioBinding.wrappedValue,
        containerExtent: availableExtent,
        orientation: splitOrientation,
        minRatio: lo,
        maxRatio: hi
      ) {
        ratioBinding.wrappedValue = updated
      }
    }
    .onPress {
      let current = SplitPaneGeometry.clampRatio(ratioBinding.wrappedValue, min: lo, max: hi)
      let midpoint = SplitPaneGeometry.clampRatio(0.5, min: lo, max: hi)
      ratioBinding.wrappedValue =
        abs(current - midpoint) < 0.02
        ? SplitPaneGeometry.clampRatio(current + 0.1, min: lo, max: hi)
        : midpoint
    }
    .onKeyDown { key in
      Self.handleDividerKey(key, orientation: splitOrientation, ratio: ratioBinding, lo: lo, hi: hi)
    }
    .onSemanticAdjust(
      onIncrement: { Self.stepRatio(by: 0.05, ratio: ratioBinding, lo: lo, hi: hi) },
      onDecrement: { Self.stepRatio(by: -0.05, ratio: ratioBinding, lo: lo, hi: hi) }
    )
  }

  @AppActor
  private static func handleDividerKey(
    _ key: KeyEvent,
    orientation: SplitOrientation,
    ratio: Binding<Float>,
    lo: Float,
    hi: Float
  ) -> Bool {
    guard key.isDown else { return false }
    let delta: Float
    switch (orientation, key.code) {
    case (.horizontal, .arrowLeft), (.vertical, .arrowUp): delta = -0.05
    case (.horizontal, .arrowRight), (.vertical, .arrowDown): delta = 0.05
    default: return false
    }
    Self.stepRatio(by: delta, ratio: ratio, lo: lo, hi: hi)
    return true
  }

  @AppActor
  private static func stepRatio(
    by delta: Float,
    ratio: Binding<Float>,
    lo: Float,
    hi: Float
  ) {
    let current = SplitPaneGeometry.clampRatio(ratio.wrappedValue, min: lo, max: hi)
    ratio.wrappedValue = SplitPaneGeometry.clampRatio(current + delta, min: lo, max: hi)
  }
}
