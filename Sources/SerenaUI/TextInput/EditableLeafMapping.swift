internal import SerenaCore
internal import SerenaEdit
internal import SerenaRuntime
internal import SerenaText

/// Binding connecting an interactive `TextField` node to its underlying `SerenaEdit.TextEdit`.
internal struct TextEditBinding {
  let controller: TextFieldController
  var onChange: (@AppActor (String) -> Void)?
}

/// Text input binding bundled with multiline (`TextEditor`), secure (`SecureField`), and
/// submit callback behavior.
internal struct TextFieldBinding {
  /// Displayed caret or IME clause captured with the text leaf, never a live controller read.
  var inputSelection: (selection: TextSelection, affinity: TextCaretAffinity)?
  var pendingSpans: (@AppActor (String) -> [TextSpan])?
  var callbacks: EditorCallbacks?
  var mappedTextRevision: UInt64 = 0
  var mappedText: String?
  var editBinding: TextEditBinding
  var isMultiline: Bool
  var isSecure: Bool
  var onSubmit: (@AppActor () -> Void)?

  /// Rebinding a field to a new controller may change the revision without invalidating
  /// the rendered bytes. Compare the full document, including breaks between leaves.
  @AppActor
  var matchesMappedDocument: Bool {
    let edit = editBinding.controller.edit
    return mappedTextRevision == edit.textRevision
      || mappedText?.utf8.elementsEqual(edit.text.utf8) == true
  }

  internal init(
    _ editBinding: TextEditBinding,
    isMultiline: Bool = false,
    isSecure: Bool = false,
    onSubmit: (@AppActor () -> Void)? = nil
  ) {
    self.editBinding = editBinding
    self.isMultiline = isMultiline
    self.isSecure = isSecure
    self.onSubmit = onSubmit
  }
}

/// Leaf bytes exclude the hard break between adjacent blocks. That break belongs to the
/// preceding leaf for selection painting. A CRLF still moves the caret by one grapheme.
internal struct EditableLeafMapping {
  let nodeID: NodeID
  let range: Range<Int>
  var separatorLength: Int = 0

  func contains(_ offset: Int) -> Bool {
    range.lowerBound <= offset && offset <= range.upperBound
  }

  func local(_ offset: Int) -> Int { min(range.count, max(0, offset - range.lowerBound)) }

  func local(_ selection: TextSelection) -> TextSelection {
    TextSelection(anchor: local(selection.anchor), head: local(selection.head))
  }

  func local(_ range: Range<Int>) -> Range<Int>? {
    let lo = local(range.lowerBound)
    let hi = local(range.upperBound)
    if lo < hi { return lo..<hi }
    if separatorLength > 0 && range.contains(self.range.upperBound) {
      return self.range.count..<(self.range.count + separatorLength)
    }
    return nil
  }

  func global(_ localRange: Range<Int>) -> Range<Int> {
    let start = range.lowerBound
    return (start + localRange.lowerBound)..<(start + localRange.upperBound)
  }
}

extension TextSelectionCoordinator {
  internal struct DisplayedSelection {
    let selection: TextSelection
    let affinity: TextCaretAffinity
    var markedRange: Range<Int>?

    func paint(for leaf: EditableLeafMapping) -> EditingSelection? {
      let headHere = leaf.contains(selection.head)
      let localSelection = leaf.local(selection.range)
      let marked = markedRange.flatMap(leaf.local)
      guard headHere || localSelection != nil || marked != nil else { return nil }
      return EditingSelection(
        selectionRanges: markedRange == nil ? localSelection.map { [$0] } ?? [] : [],
        head: TextCaret(byteOffset: leaf.local(selection.head), affinity: affinity),
        drawsCaret: headHere && selection.isCollapsed,
        markedRange: marked, selectedInMarked: markedRange == nil ? nil : localSelection
      )
    }
  }

  internal static func displayedSelections(
    for edit: TextEdit, secure: Bool
  ) -> [DisplayedSelection] {
    func offset(_ byte: Int) -> Int {
      guard secure else { return byte }
      let text = edit.text
      let end = text.utf8.index(text.startIndex, offsetBy: min(byte, text.utf8.count))
      return text[..<end].count * "•".utf8.count
    }
    func display(_ source: TextSelection) -> DisplayedSelection {
      let selection = TextSelection(anchor: offset(source.anchor), head: offset(source.head))
      let affinity: TextCaretAffinity =
        edit.isComposing && !source.isCollapsed ? .upstream : edit.caretAffinity(for: source)
      let marked = edit.imeState.markedRange.map { offset($0.lowerBound)..<offset($0.upperBound) }
      return .init(selection: selection, affinity: affinity, markedRange: marked)
    }
    var result = [display(edit.selection)]
    if edit.selections.count > 1 {
      for selection in edit.selections where selection != edit.selection {
        result.append(display(selection))
      }
    }
    return result
  }
}

extension LoweringSession {
  internal func configureEditingLeaves(
    _ leaves: [EditableLeafMapping], binding: inout TextFieldBinding,
    focused: Bool, node: inout LoweredNode
  ) {
    binding.mappedTextRevision = binding.editBinding.controller.edit.textRevision
    binding.mappedText = binding.isSecure ? nil : binding.editBinding.controller.edit.text
    let selections = TextSelectionCoordinator.displayedSelections(
      for: binding.editBinding.controller.edit, secure: binding.isSecure)
    let primary = selections[0]
    let head = primary.selection.head
    binding.inputSelection = (
      primary.markedRange == nil ? .caret(head) : primary.selection, primary.affinity
    )
    if focused, let leaf = leaves.first(where: { $0.contains(head) }) {
      node.descriptor.editingHead = EditingHead(
        leaf: leaf.nodeID,
        caret: TextCaret(byteOffset: leaf.local(head), affinity: primary.affinity))
    }
    let accent = environment.theme.palette.accent
    // Mappings are ordered with the editable leaves. Skip noneditable decorations.
    var index = 0
    func visit(_ node: inout LoweredNode) {
      guard index < leaves.count else { return }
      let leaf = leaves[index]
      if node.descriptor.id == leaf.nodeID {
        index += 1
        if node.descriptor.text?.0.isEmpty == true {
          node.descriptor.style.minWidth = .points(1.5)
          node.descriptor.style.minHeight = .points(16)
        }
        if focused {
          let paint = selections.compactMap { $0.paint(for: leaf) }
          if !paint.isEmpty {
            node.descriptor.editingSelections = paint
            node.descriptor.visual.selectionHighlightColor = accent
          }
        }
        return
      }
      for child in node.children.indices { visit(&node.children[child]) }
    }
    visit(&node)
  }
}
