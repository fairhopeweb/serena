internal import SerenaCore
internal import SerenaHostSPI
internal import SerenaUI
private import Synchronization

/// Each window owns its menu declarations and one pending popup. The environment never
/// captures a host or a raw window pointer. A closed window cannot target a reopened peer.
internal final class DesktopWindowMenus: Sendable {
  struct Popup: Sendable {
    let position: SIMD2<Float>
    let items: [CommandMenuItem]
  }

  final class Commands: Sendable {
    let menus: [CommandMenu]
    init(_ menus: [CommandMenu]) { self.menus = menus }
  }

  private struct State: Sendable {
    var popup: Popup?
    var sources: [(String, [CommandMenu])] = []
    var commands: Commands?
  }

  private let state = Mutex<State?>(State())
  private let wake: (any WindowWakeHandle)?

  init(wake: (any WindowWakeHandle)? = nil) {
    self.wake = wake
  }

  var commands: Commands? { state.withLock { $0?.commands } }

  func bind(to env: inout EnvironmentValues, canPresent: Bool) {
    if canPresent {
      env.showContextMenu = ShowContextMenuAction { [weak self] items, position in
        self?.enqueue(Popup(position: position, items: items)) ?? false
      }
    }
    env.windowCommands = WindowCommands { [weak self] source, menus in
      self?.publish(source, menus)
    }
  }

  private func publish(_ source: String, _ menus: [CommandMenu]) {
    state.withLock { current in
      guard var active = current else { return }
      if let index = active.sources.firstIndex(where: { $0.0 == source }) {
        if menus.isEmpty {
          active.sources.remove(at: index)
        } else {
          active.sources[index].1 = menus
        }
      } else if !menus.isEmpty {
        active.sources.append((source, menus))
      }
      active.commands = active.sources.isEmpty ? nil : Commands(active.sources.flatMap(\.1))
      current = active
    }
    wake?.wake()
  }

  private func enqueue(_ popup: Popup) -> Bool {
    let accepted = state.withLock { current in
      guard current != nil, current?.popup == nil else { return false }
      current?.popup = popup
      return true
    }
    if accepted { wake?.wake() }
    return accepted
  }

  func takePopup() -> Popup? {
    state.withLock { current in
      defer { current?.popup = nil }
      return current?.popup
    }
  }

  func close() {
    state.withLock { $0 = nil }
  }
}

/// The desktop pump is the sole consumer. All native calls happen outside the state locks.
internal final class DesktopMenus: Sendable {
  private struct Installation: Sendable {
    var hasSettings = false
    var commands: DesktopWindowMenus.Commands?
    var spec: NativeMenuSpec?
  }

  private let installed = Mutex(Installation())
  private let name: String
  private let declarations: [CommandMenu]
  let center: NativeMenuCenter

  init(center: NativeMenuCenter, name: String, commands: [CommandMenu]) {
    self.center = center
    self.name = name
    self.declarations = commands
  }

  func install(hasSettings: Bool, wake: @escaping @Sendable () -> Void) {
    let bar = DesktopMenuBar(name: name, hasSettings: hasSettings, menus: declarations)
    let spec = bar.spec
    if center.installMainMenu(spec, wake: wake, handlers: bar.handlers) {
      installed.withLock { $0 = Installation(hasSettings: hasSettings, spec: spec) }
    }
  }

  private func refresh(_ commands: DesktopWindowMenus.Commands?) {
    let current = installed.withLock { $0 }
    guard current.spec != nil, current.commands !== commands else { return }
    let bar = DesktopMenuBar(
      name: name, hasSettings: current.hasSettings, menus: declarations + (commands?.menus ?? []))
    let spec = bar.spec
    if current.spec == spec {
      center.updateMainMenuHandlers(bar.handlers)
    } else if !center.installMainMenu(spec, handlers: bar.handlers) {
      return
    }
    installed.withLock {
      $0.commands = commands
      $0.spec = spec
    }
  }

  func pump(
    slots: [DesktopWindowSlot], deliver: (() -> Void) -> Void = { $0() },
    openSettings: () -> Void = {}
  ) {
    // AppKit tracks the installed menu while focus and view declarations can change.
    // Resolve its selections against those handlers before installing the next snapshot.
    let selections = center.pollEvents(deliver: deliver)
    let focused = slots.first { slot in
      let state = slot.context.host.windowState
      return state.isFocused && state.isVisible && state.isOpen
        && !state.hasPendingCloseRequest && !slot.context.shouldStop
    }?.context
    refresh(focused?.appState.menus.commands)
    for case .itemSelected(let id) in selections {
      if id == NativeMenuRole.settings.id {
        if installed.withLock({ $0.hasSettings }) { openSettings() }
      } else if let focused, let shortcut = Self.editShortcut(for: id) {
        focused.appChannel.pushEvents([.key(shortcut)])
      }
    }
    for slot in slots {
      let context = slot.context
      guard let popup = context.appState.menus.takePopup(), !context.shouldStop else { continue }
      let host = context.host
      let state = host.windowState
      guard state.isOpen, state.isVisible, !state.hasPendingCloseRequest,
        let window = host.nativeWindowHandle, !window.isNull
      else { continue }
      let menu = CommandMenu("Context", items: popup.items)
      let lowered = CommandMenu.lowerToNativeSpec([menu])
      guard let items = lowered.spec.items.first?.children else { continue }
      center.showContextMenu(
        .init(items: items), in: window, at: popup.position, handlers: lowered.handlers,
        deliver: deliver)
    }
  }

  private static func editShortcut(for id: String) -> KeyEvent? {
    switch id {
    case NativeMenuRole.undo.id: KeyEvent(code: .z, modifiers: .primaryEditing)
    case NativeMenuRole.redo.id: KeyEvent(code: .z, modifiers: [.primaryEditing, .shift])
    case NativeMenuRole.cut.id: KeyEvent(code: .x, modifiers: .primaryEditing)
    case NativeMenuRole.copy.id: KeyEvent(code: .c, modifiers: .primaryEditing)
    case NativeMenuRole.paste.id: KeyEvent(code: .v, modifiers: .primaryEditing)
    case NativeMenuRole.selectAll.id: KeyEvent(code: .a, modifiers: .primaryEditing)
    default: nil
    }
  }

  func shutdown() {
    installed.withLock { $0 = Installation() }
    center.shutdown()
  }
}
