import Observation
import Serena

/// Keep one mounted native input session and a separate document and undo history per thread.
@AppActor
@Observable
final class ReferenceEditor: RichTextDocumentDelegate {
  let controller = TextFieldController()
  var isTargeted = false
  var attachments: [ComposerAttachment] = []
  private(set) var suggestionIndex: Int? = 0
  @ObservationIgnored private(set) var draftGeneration: UInt64 = 0
  @ObservationIgnored var isFocused = false
  @ObservationIgnored private(set) var caret: LayoutRect?

  @ObservationIgnored private var thread: String? = "Document review"
  @ObservationIgnored private var drafts: [String?: Draft] = [:]
  @ObservationIgnored private var lastRule: (before: TextEdit, after: TextEdit)?

  private struct Draft {
    let edit: TextEdit
    let attachments: [ComposerAttachment]
  }

  func didChangeCaretRect(_ rect: LayoutRect) { caret = rect }

  func switchThread(to destination: String?) {
    guard destination != thread else { return }
    controller.resetIMEComposition()
    drafts[thread] = Draft(edit: controller.edit, attachments: attachments)
    thread = destination
    load(drafts.removeValue(forKey: thread))
  }

  private func load(_ draft: Draft?) {
    draftGeneration &+= 1
    lastRule = nil
    suggestionIndex = 0
    controller.edit = draft?.edit ?? TextEdit()
    attachments = draft?.attachments ?? []
  }

  var editableBlocks: [EditableBlockPresentation] {
    let edit = controller.edit
    var blocks = EditableBlockPresentation.paragraphs(for: edit)
    for i in blocks.indices {
      let block = blocks[i]
      if case .task(let checked) = block.style.listStyle?.kind {
        blocks[i].leading = AnyView(
          Button(checked ? "✓" : " ") { [controller] in
            controller.edit.toggleTask(atParagraph: i)
          }
          .buttonStyle(.plain)
          .frame(width: 18, height: 18)
          .border(.teal)
          .cornerRadius(5)
          .accessibilityLabel(checked ? "Mark task incomplete" : "Mark task complete")
          .id("composer.task.\(i)")
          .nonFocusStealingInteractive())
      }
      for j in block.spans.indices {
        let local = block.spans[j].range
        let offset = block.range.lowerBound + local.lowerBound
        if edit.marks.contains(where: { $0.kind.isPill && $0.range.contains(offset) }) {
          blocks[i].spans[j].background = .init(fill: .teal.opacity(0.14), cornerRadius: 5)
        }
      }
    }
    return blocks
  }

  var canSend: Bool {
    !controller.edit.isComposing
      && (!attachments.isEmpty || controller.text.contains { !$0.isWhitespace })
  }

  func send(_ deliver: (String, [ComposerAttachment]) -> Void) {
    guard canSend else { return }
    let text = controller.edit.markdownLines().joined(separator: "\n")
    let items = attachments
    controller.resetIMEComposition()
    load(nil)
    deliver(text, items)
  }

  func changeIndent(by delta: Int) {
    updateStyle { style in
      if var list = style.listStyle {
        list.level = UInt8(clamping: min(5, Int(list.level) + delta))
        style.listStyle = list
      } else {
        style.quoteDepth = UInt8(clamping: min(5, Int(style.quoteDepth) + delta))
      }
    }
  }

  func toggleTask() {
    updateStyle { style in
      if case .task = style.listStyle?.kind {
        style.listStyle = nil
      } else {
        style.listStyle = .init(.task(checked: false), level: style.listStyle?.level ?? 0)
      }
    }
  }

  func toggleCode() {
    updateStyle { style in
      style.codeBlockLanguage = style.codeBlockLanguage == nil ? "swift" : nil
    }
  }

  private func updateStyle(_ change: (inout BlockStyle) -> Void) {
    let edit = controller.edit
    guard !edit.isComposing, var style = edit.activeBlock?.style else { return }
    change(&style)
    lastRule = nil
    controller.apply(.setBlockStyle(style))
  }

  func willInsertText(
    _ text: String, in range: Range<Int>, isIMECommit: Bool
  ) -> TextEditAction {
    lastRule = nil
    suggestionIndex = 0
    guard range.isEmpty, controller.selections.count == 1,
      text.contains(" ") || text.hasSuffix("**") || text == "*" || text == "\n"
    else { return .insert }

    // The native input method can commit the trigger over a provisional selection.
    // Parse and remember only the committed document, including for dead keys.
    var before = controller.edit
    if before.isComposing { before.resetIMEComposition() }
    guard before.selection.range == range, let next = before.applyingRule(for: text)
    else { return .insert }
    applyRule(from: before, to: next)
    return .handled
  }

  func handleEditCommand(_ command: EditCommand) -> Bool {
    defer { lastRule = nil }
    guard command == .deleteBackward, let lastRule, controller.edit == lastRule.after else {
      return false
    }
    controller.edit = lastRule.before
    return true
  }

  private func applyRule(from before: TextEdit, to after: TextEdit) {
    lastRule = (before, after)
    controller.edit = after
  }

  var suggestions: [String] {
    guard suggestionIndex != nil, let query = controller.edit.mentionQuery else { return [] }
    return Self.people.filter { $0.lowercased().hasPrefix(query.lowercased()) }
  }

  static let people = ["@Ada", "@Grace", "@Lin"]

  func complete(_ handle: String) {
    let edit = controller.edit
    guard let query = edit.mentionQuery, suggestions.contains(handle) else { return }
    applyRule(from: edit, to: edit.mention(handle, replacing: query.utf8.count))
    suggestionIndex = 0
  }

  func handleKeyDown(_ event: KeyEvent) -> KeyEventResult {
    guard event.modifiers.subtracting(.capsLock).isEmpty,
      [.arrowUp, .arrowDown, .tab, .enter, .escape].contains(event.code)
    else { return .ignored }
    let matches = suggestions
    guard !matches.isEmpty else { return .ignored }
    let index = (suggestionIndex ?? 0) % matches.count
    switch event.code {
    case .arrowDown: suggestionIndex = (index + 1) % matches.count
    case .arrowUp: suggestionIndex = (index + matches.count - 1) % matches.count
    case .escape: suggestionIndex = nil
    default: complete(matches[index])
    }
    return .handled
  }
}
