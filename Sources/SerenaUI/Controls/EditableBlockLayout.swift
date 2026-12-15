internal import SerenaA11y
internal import SerenaCore
internal import SerenaEdit
internal import SerenaLayout
internal import SerenaRuntime
internal import SerenaText

extension EditableBlockPresentation {
  /// Split without dropping empty paragraphs, including the final empty line.
  public static func paragraphs(for edit: TextEdit) -> [Self] {
    let spans = edit.textSpans()
    var result: [Self] = []
    var start = 0
    var spanIndex = 0
    func append(_ end: Int) {
      let range = start..<end
      var local: [TextSpan] = []
      while spanIndex < spans.count && spans[spanIndex].range.upperBound <= start {
        spanIndex += 1
      }
      for var span in spans[spanIndex...] {
        if span.range.lowerBound >= end { break }
        let part = span.range.clamped(to: range)
        if part.isEmpty { continue }
        span.range = (part.lowerBound - start)..<(part.upperBound - start)
        local.append(span)
      }
      let style =
        edit.blocks.indices.contains(result.count) ? edit.blocks[result.count] : .paragraph
      result.append(Self(range: range, style: style, spans: local))
    }
    var previousCR = false
    for (offset, byte) in edit.text.utf8.enumerated() {
      if byte == 13 || byte == 10 {
        if !(byte == 10 && previousCR) { append(offset) }
        start = offset + 1
      }
      previousCR = byte == 13
    }
    append(edit.utf8Count)
    return result
  }

  /// Validate against the current display buffer. A stale delegate projection can arrive
  /// during composition. Fall back to the editor's paragraphs instead of indexing stale bytes.
  internal static func validated(_ blocks: [Self], for edit: TextEdit) -> [Self] {
    let bytes = edit.text.utf8
    var end = 0
    for (index, block) in blocks.enumerated() {
      let start = block.range.lowerBound
      guard start >= end, block.range.upperBound <= bytes.count,
        start - end <= 2
      else { return paragraphs(for: edit) }
      if index == 0 {
        guard start == 0 else { return paragraphs(for: edit) }
      } else {
        let lo = bytes.index(bytes.startIndex, offsetBy: end)
        let hi = bytes.index(bytes.startIndex, offsetBy: start)
        guard let a = String.Index(lo, within: edit.text),
          let b = String.Index(hi, within: edit.text),
          ["\n", "\r", "\r\n"].contains(edit.text[a..<b])
        else { return paragraphs(for: edit) }
      }
      end = block.range.upperBound
    }
    return !blocks.isEmpty && end == bytes.count ? blocks : paragraphs(for: edit)
  }
}

extension TextEditor {
  @AppActor
  internal func lowerBlocks(
    _ blocks: [EditableBlockPresentation], controller: TextFieldController,
    path: StructuralPath, patch: StylePatch, session: inout LoweringSession
  ) -> ([LoweredNode], [EditableLeafMapping]) {
    var children: [LoweredNode] = []
    var mappings: [EditableLeafMapping] = []
    for (index, block) in blocks.enumerated() {
      let row = path.child(index)
      let leaf = row.child(0)
      let end = block.range.upperBound
      let next = index + 1 < blocks.count ? blocks[index + 1].range.lowerBound : end
      mappings.append(.init(nodeID: leaf.nodeID, range: block.range, separatorLength: next - end))
      let child = editableLeaf(
        block, text: controller.text, path: leaf, patch: patch, session: &session)
      var content = markerNodes(
        block, controller: controller, path: row, session: &session)
      let textIndex = content.count
      if controller.text.isEmpty, let overlay = hooks.placeholder {
        content.append(placeholderLayer(child, overlay: overlay, path: row, session: &session))
      } else {
        content.append(child)
      }
      if let trailing = block.trailing {
        content += session.lowerView(trailing, path: row.child(2), overlayPatch: nil)
      } else if let language = block.style.codeBlockLanguage, !language.isEmpty {
        let badge = Text(language).fontSize(11).padding(4)
          .background(session.environment.theme.palette.surface)
          .cornerRadius(4)
        content += session.lowerView(badge, path: row.child(2), overlayPatch: nil)
      }
      for idx in content.indices where idx != textIndex {
        content[idx].descriptor.style.excludesBaseline = true
      }
      children.append(
        session.makeContainerNode(
          path: row, patch: rowStyle(block, theme: session.environment.theme),
          provenance: provenance, children: content))
    }
    return (children, mappings)
  }

  /// Give the placeholder and the empty leaf the same origin, including the advance of
  /// custom leading controls, list markers, quote bars, and block padding.
  @AppActor
  private func placeholderLayer(
    _ child: LoweredNode, overlay: AnyView, path: StructuralPath, session: inout LoweringSession
  ) -> LoweredNode {
    var overlayPatch = StylePatch()
    overlayPatch.layout.position = .absolute
    overlayPatch.layout.insets = PositionInsets(top: 0, left: 0)
    overlayPatch.visual.allowsHitTesting = false
    overlayPatch.assigned.formUnion([.position, .insets, .allowsHitTesting])
    let overlayNodes = session.lowerView(overlay, path: path.child(3), overlayPatch: overlayPatch)
    var container = StylePatch()
    container.layout.flexGrow = 1
    container.layout.flexShrink = 1
    container.layout.alignItems = .stretch
    return session.makeContainerNode(
      path: path.child(-1), patch: container, provenance: provenance,
      children: [child] + overlayNodes)
  }

  @AppActor
  private func editableLeaf(
    _ block: EditableBlockPresentation, text: String, path: StructuralPath, patch: StylePatch,
    session: inout LoweringSession
  ) -> LoweredNode {
    let theme = session.environment.theme
    let bytes = TextSelectionCoordinator.utf8Slice(of: text, range: block.range)
    var childPatch = StylePatch(role: .text, label: bytes)
    childPatch.layout.flexGrow = 1
    childPatch.layout.flexShrink = 1
    childPatch.layout.minWidth = .points(1.5)
    childPatch.layout.alignSelf = .start
    var style = block.style.codeBlockLanguage == nil ? theme.typography.body : theme.typography.mono
    style.color =
      patch.foregroundStyle?.resolve(in: session.environment).primaryColor
      ?? patch.textColor ?? theme.palette.foreground
    style.fontSize = patch.fontSize ?? style.fontSize
    style.weight = patch.fontWeight ?? style.weight
    if let level = block.style.headingLevel {
      style.fontSize += Float(7 - min(6, level)) * 2
      style.weight = .bold
    }
    style.lineHeightMultiple = max(1, lineHeight / max(1, style.fontSize))
    style = block.textStyle ?? style
    style.maxLines = nil
    var text = Text(bytes, spans: block.spans)
    for span in text.spans {
      guard let metrics = span.attachment else { continue }
      text.linkRanges.removeAll { $0.range == span.range }
      var item = TextLinkRange(range: span.range, url: "")
      item.isDestination = false
      item.linkID = String(metrics.id)
      item.image = block.images[metrics.id]
      item.attachment = metrics
      item.hasHoverPaint = span.background?.hoverFill != nil
      if let delegate = hooks.delegate {
        item.hover = InlineAction { inside, rect, truncated in
          delegate.didHoverAttachment(
            id: metrics.id, rect: inside ? rect : nil, wasTruncated: truncated)
        }
      }
      text.linkRanges.append(item)
    }
    var node = session.makeLeafNode(
      path: path, patch: childPatch, text: (bytes, style), textSpans: text.spans,
      provenance: provenance)
    if !text.linkRanges.isEmpty {
      text.configureInlineContent(node: &node, path: path, in: &session)
      node.action?.isTextSelectable = false
    }
    return node
  }

  @AppActor
  private func markerNodes(
    _ block: EditableBlockPresentation, controller: TextFieldController,
    path: StructuralPath, session: inout LoweringSession
  ) -> [LoweredNode] {
    var nodes: [LoweredNode] = []
    for depth in 0..<Int(block.style.quoteDepth) {
      var bar = StylePatch()
      bar.layout.width = .points(2)
      bar.layout.alignSelf = .stretch
      bar.layout.flexShrink = 0
      bar.visual.background = session.environment.theme.palette.border
      nodes.append(
        session.makeLeafNode(
          path: path.child(4 + depth), patch: bar, text: nil, provenance: provenance))
    }
    let leading: AnyView
    if let custom = block.leading {
      leading = custom
    } else if let list = block.style.listStyle {
      switch list.kind {
      case .bullet: leading = AnyView(Text("•"))
      case .ordered(let number): leading = AnyView(Text("\(number)."))
      case .task(let checked):
        let label = checked ? "☑" : "☐"
        if let toggle = block.onToggleTask {
          leading = AnyView(Button(label) { toggle(!checked) }.nonFocusStealingInteractive())
        } else {
          let index = UTF8Boundary.paragraphIndex(of: block.range.lowerBound, in: controller.text)
          let edit = controller.edit
          if edit.blocks.indices.contains(index), case .task = edit.blocks[index].listStyle?.kind {
            let mark = Button(label) { controller.edit.toggleTask(atParagraph: index) }
            leading = AnyView(mark.nonFocusStealingInteractive())
          } else {
            leading = AnyView(Text(label))
          }
        }
      }
    } else {
      return nodes
    }
    nodes += session.lowerView(leading, path: path.child(1), overlayPatch: nil)
    return nodes
  }

  private func rowStyle(_ block: EditableBlockPresentation, theme: Theme) -> StylePatch {
    var row = StylePatch()
    row.layout.direction = .row
    row.layout.flexShrink = 0
    row.layout.alignItems = .start
    row.layout.alignSelf = .stretch
    row.layout.columnGap = 6
    row.layout.padding = block.insets
    row.layout.padding.leading += Float(block.style.listStyle?.level ?? 0) * 16
    if block.style.codeBlockLanguage != nil {
      row.visual.background = theme.palette.surfaceSubtle
      row.visual.cornerRadius = theme.radii.sm
      row.layout.padding.top += 6
      row.layout.padding.bottom += 6
      row.layout.padding.leading += 8
      row.layout.padding.trailing += 8
    }
    return row
  }
}
