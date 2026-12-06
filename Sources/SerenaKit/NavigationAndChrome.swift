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

/// Horizontal tab strip with `.tabList` / `.tab` semantics, active indicator pill, and `onSelect`.
public struct Tabs: View {
  public let items: [TabItem]
  public let selectedID: String
  public let keyPrefix: String?
  public let accessibilityLabel: String
  public let onSelect: @AppActor (String) -> Void
  public let provenance: SourceProvenance

  public init(
    items: [TabItem],
    selectedID: String,
    keyPrefix: String? = nil,
    label: String = "Tabs",
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    onSelect: @escaping @AppActor (String) -> Void
  ) {
    self.items = items
    self.selectedID = selectedID
    self.keyPrefix = keyPrefix
    self.accessibilityLabel = label
    self.onSelect = onSelect
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let theme = UIEnvironment.current.theme
    let prefix = keyPrefix ?? "tabs"
    HStack(alignment: .center, spacing: theme.spacing.xs) {
      ForEach(items) { item in
        tabButton(item: item, theme: theme, prefix: prefix)
      }
    }
    .padding(theme.spacing.xs)
    .fill(theme.palette.surfaceSubtle)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
    .role(.tabList)
    .label(accessibilityLabel)
  }

  @AppActor
  private func tabButton(item: TabItem, theme: Theme, prefix: String) -> StyledView {
    let isSelected = item.id == selectedID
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
    let selectAction = onSelect
    let itemID = item.id

    let base = VStack(alignment: .center, spacing: 3) {
      HStack(alignment: .center, spacing: theme.spacing.xs) {
        Text(item.title)
          .font(theme.typography.callout)
          .fontWeight(isSelected ? .semiBold : .medium)
          .foregroundColor(textColor)
        if let badgeText = item.badge, !badgeText.isEmpty {
          Badge(badgeText, variant: isSelected ? .accent : .neutral)
        }
      }
      Box()
        .frame(width: .percent(1.0), height: .points(2))
        .fill(indicatorFill)
        .cornerRadius(theme.radii.pill)
        .motion(theme.motion.standard)
    }
    .padding(horizontal: theme.spacing.md, vertical: 6)
    .fill(pillFill)
    .cornerRadius(theme.radii.sm)
    .motion(theme.motion.standard)
    .role(.tab)
    .label(item.title)
    .checked(isSelected)
    .disabled(item.isDisabled)
    .focusable(!item.isDisabled)
    .id("\(prefix).tab.\(item.id)")

    if item.isDisabled {
      return base
    }
    return base.onPress {
      selectAction(itemID)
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
      machineEvent = .pointerMove(position: event.position, threshold: 1.0)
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

/// Two-pane resizable container respecting a clamped `ratio` (`minRatio...maxRatio`) with drag
/// handle.
public struct SplitPane<First: View, Second: View>: View {
  public let orientation: SplitOrientation
  public let ratio: Float
  public let minRatio: Float
  public let maxRatio: Float
  public let dividerThickness: Float
  public let keyPrefix: String?
  public let onRatioChange: (@AppActor (Float) -> Void)?
  public let provenance: SourceProvenance
  public let first: First
  public let second: Second

  public init(
    orientation: SplitOrientation = .horizontal,
    ratio: Float = 0.5,
    minRatio: Float = 0.15,
    maxRatio: Float = 0.85,
    dividerThickness: Float = 6,
    keyPrefix: String? = nil,
    onRatioChange: (@AppActor (Float) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder first: () -> First,
    @ViewBuilder second: () -> Second
  ) {
    self.orientation = orientation
    self.minRatio = minRatio
    self.maxRatio = maxRatio
    self.ratio = SplitPaneGeometry.clampRatio(ratio, min: minRatio, max: maxRatio)
    self.dividerThickness = dividerThickness.isFinite ? max(dividerThickness, 2) : 6
    self.keyPrefix = keyPrefix
    self.onRatioChange = onRatioChange
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.first = first()
    self.second = second()
  }

  /// Clamped split ratio in `[minRatio, maxRatio]`.
  public var clampedRatio: Float {
    ratio
  }

  public var body: some View {
    let theme = UIEnvironment.current.theme
    let prefix = keyPrefix ?? "split"
    let firstWeight = ratio
    let secondWeight = max(1.0 - ratio, 0.05)

    switch orientation {
    case .horizontal:
      HStack(alignment: .stretch, spacing: 0) {
        Box { first }
          .frame(width: .points(0), height: .percent(1.0))
          .flexGrow(firstWeight)
          .flexShrink(1)
          .clipToBounds(true)
          .id("\(prefix).first")
        dragHandle(theme: theme, prefix: prefix)
        Box { second }
          .frame(width: .points(0), height: .percent(1.0))
          .flexGrow(secondWeight)
          .flexShrink(1)
          .clipToBounds(true)
          .id("\(prefix).second")
      }
      .frame(width: .percent(1.0), height: .percent(1.0))
      .role(.group)
      .label("Split Pane")

    case .vertical:
      VStack(alignment: .stretch, spacing: 0) {
        Box { first }
          .frame(width: .percent(1.0), height: .points(0))
          .flexGrow(firstWeight)
          .flexShrink(1)
          .clipToBounds(true)
          .id("\(prefix).first")
        dragHandle(theme: theme, prefix: prefix)
        Box { second }
          .frame(width: .percent(1.0), height: .points(0))
          .flexGrow(secondWeight)
          .flexShrink(1)
          .clipToBounds(true)
          .id("\(prefix).second")
      }
      .frame(width: .percent(1.0), height: .percent(1.0))
      .role(.group)
      .label("Split Pane")
    }
  }

  @AppActor
  private func dragHandle(theme: Theme, prefix: String) -> StyledView {
    let isHorizontal = orientation == .horizontal
    let gripWidth: Float = isHorizontal ? 2 : 28
    let gripHeight: Float = isHorizontal ? 28 : 2
    let pct = Int((ratio * 100.0).rounded())

    let handle = VStack(alignment: .center, justify: .center) {
      Box()
        .frame(width: gripWidth, height: gripHeight)
        .fill(theme.palette.borderStrong)
        .cornerRadius(theme.radii.pill)
    }
    .frame(
      width: isHorizontal ? .points(dividerThickness) : .percent(1.0),
      height: isHorizontal ? .percent(1.0) : .points(dividerThickness)
    )
    .flexShrink(0)
    .fill(theme.palette.surfaceSubtle)
    .role(.separator)
    .label("Resize split pane")
    .value("\(pct)%")
    .focusable(onRatioChange != nil)
    .id("\(prefix).handle")

    guard let onRatioChange else {
      return handle
    }
    let current = ratio
    let lo = minRatio
    let hi = maxRatio
    return handle.onPress {
      let midpoint = SplitPaneGeometry.clampRatio(0.5, min: lo, max: hi)
      let next =
        abs(current - midpoint) < 0.02
        ? SplitPaneGeometry.clampRatio(current + 0.1, min: lo, max: hi)
        : midpoint
      onRatioChange(next)
    }
  }
}
