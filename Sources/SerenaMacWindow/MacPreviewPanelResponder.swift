#if os(macOS)
  private import SerenaCore

  /// The panel is owned by the system and typed by the app leaf. A single selected
  /// registration receives matching begin/end callbacks even if registrations change.
  @MainActor
  package final class MacPreviewPanelResponder {
    private struct Entry {
      weak var responder: MacPreviewPanelResponder?
    }

    private static var handoffs = AttemptSequence()
    private static var entries: [Entry] = []
    private static weak var selected: MacPreviewPanelResponder?
    private static weak var pendingPanel: AnyObject?
    private static var controlling: MacPreviewPanelResponder?
    private static weak var controlledPanel: AnyObject?
    private let acceptsControl: @MainActor (AnyObject) -> Bool
    private let beginControl: @MainActor (AnyObject) -> Void
    private let endControl: @MainActor (AnyObject) -> Void

    private init(
      accepts: @escaping @MainActor (AnyObject) -> Bool,
      begin: @escaping @MainActor (AnyObject) -> Void,
      end: @escaping @MainActor (AnyObject) -> Void
    ) {
      acceptsControl = accepts
      beginControl = begin
      endControl = end
    }

    package static func register(
      accepts: @escaping @MainActor (AnyObject) -> Bool,
      begin: @escaping @MainActor (AnyObject) -> Void,
      end: @escaping @MainActor (AnyObject) -> Void
    ) -> @MainActor @Sendable () -> Void {
      let responder = MacPreviewPanelResponder(accepts: accepts, begin: begin, end: end)
      entries.removeAll { $0.responder == nil }
      entries.append(Entry(responder: responder))
      return {
        entries.removeAll { $0.responder == nil || $0.responder === responder }
        if selected === responder { selected = nil }
        if controlling === responder, let panel = controlledPanel { self.end(panel) }
      }
    }

    internal static func accepts(_ panel: AnyObject) -> Bool {
      let attempt = handoffs.next()
      selected = nil
      pendingPanel = nil
      for entry in entries.reversed() {
        guard let candidate = entry.responder else { continue }
        let accepted = candidate.acceptsControl(panel)
        guard handoffs.current == attempt else { return false }
        guard accepted, entries.contains(where: { $0.responder === candidate }) else { continue }
        pendingPanel = panel
        selected = candidate
        return true
      }
      return false
    }

    internal static func begin(_ panel: AnyObject) {
      guard pendingPanel === panel, let selected else { return }
      self.selected = nil
      pendingPanel = nil
      guard controlling !== selected || controlledPanel !== panel else { return }
      // Ending control calls arbitrary app code. It can withdraw the candidate or
      // complete another handoff before this stack frame resumes.
      let attempt = handoffs.next()
      if let current = controlledPanel { end(current) }
      guard handoffs.current == attempt, entries.contains(where: { $0.responder === selected })
      else { return }
      controlling = selected
      controlledPanel = panel
      selected.beginControl(panel)
    }

    internal static func end(_ panel: AnyObject) {
      guard controlledPanel === panel, let owner = controlling else { return }
      controlling = nil
      controlledPanel = nil
      owner.endControl(panel)
    }
  }
#endif
