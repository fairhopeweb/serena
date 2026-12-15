internal import SerenaA11y
internal import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime
internal import SerenaText

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

extension Text {
  @AppActor
  internal func configureInlineContent(
    node: inout LoweredNode, path: StructuralPath, in session: inout LoweringSession
  ) {
    let selectable = session.environment.textSelectionEnabled && !content.isEmpty
    guard selectable || !linkRanges.isEmpty else { return }
    var record =
      node.action
      ?? ActionRecord(
        nodeID: path.nodeID, key: node.descriptor.key,
        disabled: node.semantic.states.contains(.disabled), scrollEnabled: false
      )
    if selectable { record.isTextSelectable = true }
    guard !linkRanges.isEmpty else {
      node.action = record
      return
    }
    var rules: [InlineSelectionRule] = []
    var images: [Range<Int>: NodeImage] = [:]
    var links: [TextLinkRange] = []
    for link in linkRanges {
      if let rule = link.selectionRule { rules.append(rule) }
      if let image = link.image, let metrics = link.attachment {
        images[link.range] = image.inlineImage(
          size: SIMD2(metrics.width, metrics.ascent + metrics.descent),
          environment: session.environment, scale: session.scale
        )
      }
      if link.isInteractive, let action = link.bind(in: session) { links.append(action) }
    }
    if !images.isEmpty { node.descriptor.inlineImages = images }
    if !rules.isEmpty { node.descriptor.inlineSelections = rules }
    if links.contains(where: { $0.menu != nil }) {
      configureInlineMenus(links: &links, node: node, path: path, in: &session)
    }
    if !links.isEmpty { record.textLinkRanges = links }
    if !links.isEmpty || selectable { node.action = record }
  }

  @AppActor
  private func configureInlineMenus(
    links: inout [TextLinkRange], node: LoweredNode, path: StructuralPath,
    in session: inout LoweringSession
  ) {
    let menuPath = path.child(tag: 0x56, value: 5)
    let state = ContextMenuState.retain(at: menuPath, in: &session)
    for idx in links.indices where links[idx].menu != nil {
      let range = links[idx].range
      let id = links[idx].linkID ?? links[idx].url
      links[idx].showMenu = InlineAction { point in
        state.inlineRange = range
        state.inlineID = id
        state.anchorPoint = point
        state.highlightedIndex = nil
        state.isOpen = true
      }
    }
    guard state.isOpen,
      let link = links.first(where: {
        $0.range == state.inlineRange && ($0.linkID ?? $0.url) == state.inlineID
      }), let menu = link.menu
    else { return }
    let presenter = ContextMenuModifierView(
      base: EmptyView(), fileID: #fileID, line: #line, column: #column, menuItems: menu.value
    )
    presenter.present(
      for: [node], state: state, path: menuPath, overlayPatch: nil, in: &session
    )
  }
}

extension TextLinkRange {
  fileprivate var selectionRule: InlineSelectionRule? {
    guard selection != .character || copyReplacement != nil else { return nil }
    let mode: InlineSelectionRule.Mode =
      switch selection {
      case .character: .character
      case .atomic: .atomic
      case .skip: .skip
      }
    return InlineSelectionRule(range, mode: mode, replacement: copyReplacement)
  }

  /// Bind fresh actions in their declaring environment on every lowering, independent of shape.
  @AppActor
  fileprivate func bind(in session: LoweringSession) -> TextLinkRange? {
    var action = self
    action.image = nil
    let layer = session.environmentLayer
    if let custom = onOpen {
      action.onOpen = { value in layer.withCurrent { custom(value) } }
    } else if isDestination, isURL {
      // Only the app can determine whether a local URL lies within its authorized scope.
      if let parsed = URL(string: url), !parsed.isFileURL {
        let openURL = session.environment.openURL
        action.onOpen = { _ in layer.withCurrent { _ = openURL(parsed) } }
      } else {
        action.isDestination = false
      }
    }
    if let handler = hover?.value {
      action.hover = InlineAction { inside, bounds, truncated in
        layer.withCurrent { handler(inside, bounds, truncated) }
      }
    }
    return action.isInteractive ? action : nil
  }
}

extension PointerArena {
  internal func showInlineMenu(
    at point: SIMD2<Float>, hits: [PickHit], tables: CommitTableIndex, session: AppSession
  ) -> Bool {
    for hit in hits {
      guard let record = tables.actionsByNodeID[hit.nodeID], !record.disabled,
        !record.textLinkRanges.isEmpty,
        let fragment = session.inlineTextHit(at: point, in: hit),
        let link = record.textLinkRanges.first(where: { $0.range == fragment.range }),
        let show = link.showMenu
      else { continue }
      show.value(point)
      return true
    }
    return false
  }
}
