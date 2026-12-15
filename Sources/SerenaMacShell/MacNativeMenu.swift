#if os(macOS)
  private import AppKit
  package import SerenaCore
  package import SerenaHostSPI
  private import SerenaMacWindow
  private import Synchronization

  /// Pure-Swift macOS `NSMenu` main application menu bar and context menu driver with ARC-safe
  /// off-main teardown and wake-outside-lock event delivery.
  @safe
  package final class MacNativeMenuDriver: NativeMenuDriver, Sendable {
    private static let ringCapacity: Int = 128
    private static let maxDepth: Int = 16

    private struct RingStorage: Sendable {
      var events: [NativeMenuEvent] = []
      var wake: (@Sendable () -> Void)?
      var isDestroyed: Bool = false
    }

    private final class SharedState: Sendable {
      let storage = Mutex(RingStorage())

      func pushItemSelected(_ id: String) {
        guard !id.isEmpty else { return }
        let wake: (@Sendable () -> Void)? = storage.withLock { current in
          guard !current.isDestroyed else { return nil }
          if current.events.count >= MacNativeMenuDriver.ringCapacity {
            current.events.removeFirst()
          }
          current.events.append(.itemSelected(id: id))
          return current.wake
        }
        wake?()
      }
    }

    @MainActor
    private final class MenuTarget: NSObject, NSMenuItemValidation {
      private let state: SharedState?
      private var editActions: [String: Selector] = [:]
      private var disabled: Set<String> = []
      private var servicesItem: NSMenuItem?
      private var borrowedFrom: NSMenuItem?
      private var previous: (main: NSMenu?, windows: NSMenu?, help: NSMenu?)?
      private var windows: NSMenu?
      private var help: NSMenu?
      private(set) var activeMainMenu: NSMenu?
      private(set) var selectedID: String?

      init(state: SharedState?) {
        self.state = state
        super.init()
      }

      @objc
      func handleMenuItem(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
          let id = item.representedObject as? String,
          !id.isEmpty
        else {
          return
        }
        guard let state else {
          selectedID = id
          return
        }
        if let selector = editActions[id],
          NSApp.sendAction(selector, to: nil, from: item)
        {
          return
        }
        state.pushItemSelected(id)
      }

      func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let id = menuItem.representedObject as? String else { return false }
        return !disabled.contains(id)
      }

      func install(_ spec: NativeMenuSpec, on app: NSApplication) {
        uninstall()
        guard !spec.items.isEmpty else { return }
        let menu = buildMenu(from: spec.items, isMainMenu: true)
        previous = (app.mainMenu, app.windowsMenu, app.helpMenu)
        // AppKit may retain SDL's registered Services menu despite reassignment. Move
        // that exact submenu to the new owner, keeping the original available to restore.
        if let servicesItem, let registered = app.servicesMenu,
          let owner = previous?.main?.items.compactMap(\.submenu).flatMap(\.items)
            .first(where: { $0.submenu === registered })
        {
          borrowedFrom = owner
          owner.submenu = nil
          servicesItem.submenu = registered
        }
        activeMainMenu = menu
        app.mainMenu = menu
        if let windows { app.windowsMenu = windows }
        if let help { app.helpMenu = help }
        if let services = servicesItem?.submenu { app.servicesMenu = services }
      }

      func uninstall() {
        guard let menu = activeMainMenu else { return }
        if let app = NSApp {
          if let services = servicesItem?.submenu {
            servicesItem?.submenu = nil
            if let borrowedFrom {
              borrowedFrom.submenu = services
            } else if app.servicesMenu === services {
              app.servicesMenu = nil
            }
          }
          let restoreWindows = windows != nil && app.windowsMenu === windows
          let restoreHelp = help != nil && app.helpMenu === help
          if app.mainMenu === menu { app.mainMenu = previous?.main }
          if restoreWindows { app.windowsMenu = previous?.windows }
          if restoreHelp { app.helpMenu = previous?.help }
        }
        detachAllTargets(in: menu)
        activeMainMenu = nil
        previous = nil
        borrowedFrom = nil
        servicesItem = nil
        windows = nil
        help = nil
        editActions.removeAll()
        disabled.removeAll()
      }

      func detachAllTargets(in menu: NSMenu, depth: Int = 0) {
        guard depth <= MacNativeMenuDriver.maxDepth else { return }
        for item in menu.items {
          item.target = nil
          item.action = nil
          if let sub = item.submenu {
            detachAllTargets(in: sub, depth: depth + 1)
          }
        }
      }

      func buildMenu(from items: [NativeMenuItem], isMainMenu: Bool, depth: Int = 0) -> NSMenu {
        let menu = NSMenu(title: "")
        menu.autoenablesItems = items.contains { $0.role?.responderAction != nil }
        guard depth <= MacNativeMenuDriver.maxDepth else { return menu }
        for spec in items {
          if spec.isSeparator {
            menu.addItem(.separator())
            continue
          }
          let keyEq = spec.shortcutCode?.menuCharacter ?? spec.keyEquivalent ?? ""
          let mi = NSMenuItem(
            title: spec.title,
            action: #selector(handleMenuItem(_:)),
            keyEquivalent: keyEq
          )
          if let action = spec.role?.responderAction {
            mi.action = action
            mi.target = nil
          } else {
            mi.target = self
            editActions[spec.id] = spec.role?.editingAction
            if !spec.isEnabled { disabled.insert(spec.id) }
          }
          mi.isEnabled = spec.isEnabled
          mi.state = spec.isChecked ? .on : .off
          if !keyEq.isEmpty {
            var mask = Self.mapModifiers(spec.modifiers)
            if spec.shortcutCode?.isNumberPad == true { mask.insert(.numericPad) }
            if spec.shortcutCode == .capsLock { mask.insert(.capsLock) }
            mi.keyEquivalentModifierMask = mask
          }
          if !spec.id.isEmpty {
            mi.representedObject = spec.id
          }
          if isMainMenu || spec.role == .services || !spec.children.isEmpty {
            let sub = buildMenu(from: spec.children, isMainMenu: false, depth: depth + 1)
            sub.title = spec.title
            switch spec.role {
            case .windowsMenu: windows = sub
            case .helpMenu: help = sub
            case .services: servicesItem = mi
            default: break
            }
            mi.submenu = sub
            mi.action = nil
            mi.target = nil
          }
          menu.addItem(mi)
        }
        return menu
      }

      func performItem(id targetID: String, in menu: NSMenu, depth: Int = 0) -> Bool {
        guard depth <= MacNativeMenuDriver.maxDepth else { return false }
        for (index, item) in menu.items.enumerated() {
          if let rep = item.representedObject as? String, rep == targetID {
            guard item.isEnabled && item.action != nil else { return false }
            menu.performActionForItem(at: index)
            return true
          }
          if let sub = item.submenu, performItem(id: targetID, in: sub, depth: depth + 1) {
            return true
          }
        }
        return false
      }

      private static func mapModifiers(_ modifiers: KeyModifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.alt) { flags.insert(.option) }
        if modifiers.contains(.meta) { flags.insert(.command) }
        if modifiers.contains(.capsLock) { flags.insert(.capsLock) }
        return flags
      }
    }

    private final class TargetBox: Sendable {
      @MainActor
      var target: MenuTarget?

      @MainActor
      func ensureTarget(state: SharedState) -> MenuTarget {
        if let existing = target { return existing }
        let created = MenuTarget(state: state)
        self.target = created
        return created
      }

      @MainActor
      func teardown() {
        target?.uninstall()
        target = nil
      }
    }

    private let state = SharedState()
    private let targetBox = TargetBox()

    package init() {}

    deinit {
      shutdown()
    }

    @discardableResult
    package func installMainMenu(_ spec: NativeMenuSpec, wake: (@Sendable () -> Void)?) -> Bool {
      let alive = state.storage.withLock { current -> Bool in
        guard !current.isDestroyed else { return false }
        if let wake { current.wake = wake }
        return true
      }
      guard alive else { return false }
      let shared = state
      let box = targetBox
      return MacThread0Trampoline.runIfMainThread {
        guard shared.storage.withLock({ !$0.isDestroyed }) else { return false }
        let target = box.ensureTarget(state: shared)
        target.install(spec, on: NSApplication.shared)
        return true
      } ?? false
    }

    /// A non-null handle must refer to a live object. The cast checks its type, not its lifetime.
    @MainActor
    private static func checkedNSWindow(from handle: NativeSurfaceHandle) -> NSWindow? {
      guard let raw = unsafe handle.rawPointer else { return nil }
      let object = unsafe Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue()
      return object as? NSWindow
    }

    /// Called synchronously by the desktop loop while the owning window is alive.
    package func showContextMenu(
      _ spec: NativeMenuSpec,
      in windowHandle: NativeSurfaceHandle,
      at position: SIMD2<Float>
    ) -> String? {
      guard !spec.items.isEmpty, position.x.isFinite, position.y.isFinite else { return nil }
      let shared = state
      return MacThread0Trampoline.runIfMainThread { () -> String? in
        guard shared.storage.withLock({ !$0.isDestroyed }),
          let win = Self.checkedNSWindow(from: windowHandle), let cv = win.contentView
        else { return nil }
        let target = MenuTarget(state: nil)
        let menu = target.buildMenu(from: spec.items, isMainMenu: false)
        defer { target.detachAllTargets(in: menu) }
        let y = CGFloat(position.y)
        let point = NSPoint(
          x: cv.bounds.minX + CGFloat(position.x),
          y: cv.isFlipped ? cv.bounds.minY + y : cv.bounds.maxY - y)
        _ = menu.popUp(positioning: nil, at: point, in: cv)
        return target.selectedID
      } ?? nil
    }

    /// Invokes a named menu item through `NSMenu.performActionForItem(at:)` for hardware tests.
    @discardableResult
    package func performItemForTesting(id: String) -> Bool {
      guard !id.isEmpty && !id.utf8.contains(0) else { return false }
      let box = targetBox
      return MacThread0Trampoline.runIfMainThread {
        guard let target = box.target, let menu = target.activeMainMenu else { return false }
        return target.performItem(id: id, in: menu)
      } ?? false
    }

    /// Simulates a menu item event from any thread for wake-vs-destroy concurrency tests.
    @discardableResult
    package func simulateItemForTesting(id: String) -> Bool {
      guard !id.isEmpty && !id.utf8.contains(0) else { return false }
      let alive = state.storage.withLock { !$0.isDestroyed }
      guard alive else { return false }
      state.pushItemSelected(id)
      return true
    }

    package func drainEvents() -> [NativeMenuEvent] {
      state.storage.withLock { current in
        guard !current.events.isEmpty else { return [] }
        var drained: [NativeMenuEvent] = []
        swap(&drained, &current.events)
        return drained
      }
    }

    package func shutdown() {
      let shouldTeardown = state.storage.withLock { current -> Bool in
        let wasAlive = !current.isDestroyed
        current.isDestroyed = true
        current.wake = nil
        current.events.removeAll(keepingCapacity: false)
        return wasAlive
      }
      guard shouldTeardown else { return }
      let box = targetBox
      MacThread0Trampoline.performOnMainThread {
        box.teardown()
      }
    }
  }
#endif
