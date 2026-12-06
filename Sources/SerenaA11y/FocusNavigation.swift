public import SerenaCore
private import SerenaLayout

/// Current focus target and active modal scope tracked by `FocusStateMachine`.
public enum FocusTargetState: Sendable, Equatable, Hashable {
  case unfocused
  case focused(nodeID: SemanticNodeID, scopeID: SemanticNodeID?)

  public var nodeID: SemanticNodeID? {
    switch self {
    case .unfocused: return nil
    case .focused(let nodeID, _): return nodeID
    }
  }

  public var scopeID: SemanticNodeID? {
    switch self {
    case .unfocused: return nil
    case .focused(_, let scopeID): return scopeID
    }
  }
}

/// Cardinal direction for 2D spatial focus movement (arrow keys, D-pad, or gamepad).
@frozen
public enum FocusDirection: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case up = 0
  case down = 1
  case left = 2
  case right = 3
}

/// Active modal trap entry recording the focus target to restore when the modal exits.
@frozen
public struct ModalScopeRecord: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let scopeID: SemanticNodeID
  public let restoreFocusID: SemanticNodeID?
  public let isExplicit: Bool

  public init(
    scopeID: SemanticNodeID,
    restoreFocusID: SemanticNodeID? = nil,
    isExplicit: Bool = true
  ) {
    self.scopeID = scopeID
    self.restoreFocusID = restoreFocusID
    self.isExplicit = isExplicit
  }
}

/// Complete pure state owned by `FocusStateMachine`.
public struct FocusMachineState: Sendable, Equatable {
  public var focus: FocusTargetState
  public var tree: SemanticTree?
  public var modalStack: [ModalScopeRecord]
  public var dismissedModalScopes: Set<SemanticNodeID>
  public var attempt: Attempt

  public init(
    focus: FocusTargetState = .unfocused,
    tree: SemanticTree? = nil,
    modalStack: [ModalScopeRecord] = [],
    dismissedModalScopes: Set<SemanticNodeID> = [],
    attempt: Attempt = Attempt(rawValue: 0)
  ) {
    self.focus = focus
    self.tree = tree
    self.modalStack = modalStack
    self.dismissedModalScopes = dismissedModalScopes
    self.attempt = attempt
  }

  public var focusedNodeID: SemanticNodeID? { focus.nodeID }

  /// Topmost active modal scope currently trapping keyboard focus, if any.
  public var activeScopeID: SemanticNodeID? {
    guard let tree else {
      return modalStack.last(where: { !dismissedModalScopes.contains($0.scopeID) })?.scopeID
    }
    return FocusNavigator.activeModalScope(
      in: tree,
      modalStack: modalStack,
      dismissed: dismissedModalScopes
    )
  }
}

/// Input events driving `FocusStateMachine`.
public enum FocusEvent: Sendable, Equatable {
  case focus(SemanticNodeID)
  case blur
  case tabNext
  case tabPrevious
  case move(FocusDirection)
  case enterModal(SemanticNodeID)
  case exitModal
  case treeUpdated(SemanticTree)
}

/// Side effects emitted by pure `FocusStateMachine` transitions.
public enum FocusEffect: Sendable, Equatable {
  case focusChanged(from: SemanticNodeID?, to: SemanticNodeID?, attempt: Attempt)
  case scrollIntoView(SemanticNodeID)
  case modalEntered(SemanticNodeID)
  case modalExited(SemanticNodeID)
}

/// Pure keyboard and spatial focus traversal helpers over a `SemanticTree`.
public enum FocusNavigator {
  /// Returns focusable node IDs in deterministic pre-order, skipping disabled and hidden subtrees.
  ///
  /// When `scopeID` is non-nil, traversal is strictly confined to that interactive subtree.
  /// When `scopeID` is nil and `respectModalScope` is true, traversal confines itself to the
  /// tree's topmost interactive `.modal` scope if one exists.
  public static func focusableOrder(
    in tree: SemanticTree,
    scopeID: SemanticNodeID? = nil,
    respectModalScope: Bool = true
  ) -> [SemanticNodeID] {
    let effectiveScope = scopeID ?? (respectModalScope ? tree.topmostModalScopeID() : nil)
    if let effectiveScope, !tree.isInteractive(effectiveScope) {
      return []
    }
    var result: [SemanticNodeID] = []
    tree.traversePreOrder(
      from: effectiveScope,
      skipHiddenSubtrees: true,
      skipDisabledSubtrees: true
    ) { node, _ in
      if node.isFocusable {
        result.append(node.id)
      }
    }
    return result
  }

  /// Resolves the active modal scope from an explicit modal stack and tree `.modal` nodes.
  public static func activeModalScope(
    in tree: SemanticTree,
    modalStack: [ModalScopeRecord],
    dismissed: Set<SemanticNodeID> = []
  ) -> SemanticNodeID? {
    let top = modalStack.last { entry in
      guard !dismissed.contains(entry.scopeID), tree.isInteractive(entry.scopeID) else {
        return false
      }
      return entry.isExplicit || (tree.node(for: entry.scopeID)?.isModalScope == true)
    }
    if let top {
      var nestedModal: SemanticNodeID?
      tree.traversePreOrder(
        from: top.scopeID,
        skipHiddenSubtrees: true,
        skipDisabledSubtrees: true
      ) { node, _ in
        if node.id != top.scopeID && node.isModalScope && !dismissed.contains(node.id) {
          nestedModal = node.id
        }
      }
      return nestedModal ?? top.scopeID
    }
    return tree.topmostModalScopeID(ignoring: dismissed)
  }

  /// Finds the best next focusable node from `currentID` along `direction` using 2D geometry.
  public static func nextFocusable(
    from currentID: SemanticNodeID,
    direction: FocusDirection,
    in tree: SemanticTree,
    scopeID: SemanticNodeID? = nil,
    respectModalScope: Bool = true
  ) -> SemanticNodeID? {
    guard let sourceNode = tree.node(for: currentID),
      let sourceBox = RectBox(sourceNode.bounds)
    else {
      return nil
    }
    let candidates = focusableOrder(
      in: tree,
      scopeID: scopeID,
      respectModalScope: respectModalScope
    )
    var bestID: SemanticNodeID?
    var bestScore = Double.infinity

    for candidateID in candidates where candidateID != currentID {
      guard let candidateNode = tree.node(for: candidateID),
        let candidateBox = RectBox(candidateNode.bounds),
        let score = directionalScore(from: sourceBox, to: candidateBox, direction: direction)
      else {
        continue
      }
      if score < bestScore {
        bestScore = score
        bestID = candidateID
      }
    }
    return bestID
  }

  private struct RectBox {
    let minX: Double
    let minY: Double
    let maxX: Double
    let maxY: Double
    let midX: Double
    let midY: Double

    init?(_ r: LayoutRect) {
      guard r.x.isFinite && r.y.isFinite && r.width.isFinite && r.height.isFinite else {
        return nil
      }
      let w = max(Double(r.width), 0.0)
      let h = max(Double(r.height), 0.0)
      self.minX = Double(r.x)
      self.minY = Double(r.y)
      self.maxX = self.minX + w
      self.maxY = self.minY + h
      self.midX = self.minX + w * 0.5
      self.midY = self.minY + h * 0.5
    }
  }

  private static func directionalScore(
    from src: RectBox,
    to cand: RectBox,
    direction: FocusDirection
  ) -> Double? {
    let horizontal = direction == .left || direction == .right
    let positive = direction == .right || direction == .down
    let srcMidP = horizontal ? src.midX : src.midY
    let candMidP = horizontal ? cand.midX : cand.midY
    let primary = positive ? (candMidP - srcMidP) : (srcMidP - candMidP)
    guard primary > 1e-4 else { return nil }

    let signedGap: Double
    if horizontal {
      signedGap = positive ? (cand.minX - src.maxX) : (src.minX - cand.maxX)
    } else {
      signedGap = positive ? (cand.minY - src.maxY) : (src.minY - cand.maxY)
    }

    let srcCrossMin = horizontal ? src.minY : src.minX
    let srcCrossMax = horizontal ? src.maxY : src.maxX
    let candCrossMin = horizontal ? cand.minY : cand.minX
    let candCrossMax = horizontal ? cand.maxY : cand.maxX
    let overlap = min(srcCrossMax, candCrossMax) - max(srcCrossMin, candCrossMin)
    let centerCross = abs(
      (horizontal ? cand.midY : cand.midX) - (horizontal ? src.midY : src.midX)
    )
    let primaryDist = signedGap >= 0.0 ? signedGap : primary

    if overlap > 0.0 {
      let crossWeight = centerCross * 0.25
      return primaryDist * primaryDist + 13.0 * crossWeight * crossWeight
    }
    let crossGap = max(candCrossMin - srcCrossMax, srcCrossMin - candCrossMax)
    let crossDist = crossGap + centerCross * 0.5
    return primaryDist * primaryDist + 13.0 * crossDist * crossDist
  }
}

/// Explicit pure `SerenaCore.StateMachine` managing keyboard focus, modal traps, and recovery.
public enum FocusStateMachine: StateMachine {
  public typealias State = FocusMachineState
  public typealias Event = FocusEvent
  public typealias Effect = FocusEffect

  /// Convenience forwarding to `FocusNavigator.nextFocusable(from:direction:in:scopeID:)`.
  public static func nextFocusable(
    from currentID: SemanticNodeID,
    direction: FocusDirection,
    in tree: SemanticTree,
    scopeID: SemanticNodeID? = nil
  ) -> SemanticNodeID? {
    FocusNavigator.nextFocusable(
      from: currentID,
      direction: direction,
      in: tree,
      scopeID: scopeID
    )
  }

  public static func step(
    state: inout FocusMachineState,
    sequence: inout AttemptSequence,
    event: FocusEvent
  ) -> Effects<FocusEffect> {
    switch event {
    case .focus(let targetID):
      return handleFocus(targetID, state: &state, sequence: &sequence)
    case .blur:
      return handleBlur(state: &state, sequence: &sequence)
    case .tabNext:
      return handleTab(forward: true, state: &state, sequence: &sequence)
    case .tabPrevious:
      return handleTab(forward: false, state: &state, sequence: &sequence)
    case .move(let direction):
      return handleMove(direction, state: &state, sequence: &sequence)
    case .enterModal(let scopeID):
      return handleEnterModal(scopeID, state: &state, sequence: &sequence)
    case .exitModal:
      return handleExitModal(state: &state, sequence: &sequence)
    case .treeUpdated(let newTree):
      return handleTreeUpdated(newTree, state: &state, sequence: &sequence)
    }
  }
}
