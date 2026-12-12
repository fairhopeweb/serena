#if os(macOS)
  private import AppKit
  package import SerenaHostSPI
  private import SerenaMacWindow
  private import Synchronization

  /// Pure-Swift macOS `NSStatusItem` + `NSMenu` driver with ARC-managed RGBA8 `NSImage` rendering,
  /// wake-outside-lock delivery, and Thread-0-marshaled off-main teardown.
  @safe
  package final class MacSystemTrayDriver: SystemTrayDriver, Sendable {
    private static let ringCapacity: Int = 128

    private struct EventStorage: Sendable {
      var events: [SystemTrayEvent] = []
      var wake: (@Sendable () -> Void)?
      var isDestroyed: Bool = false
    }

    private final class ItemSharedState: Sendable {
      let itemID: String
      let storage: Mutex<EventStorage>

      init(itemID: String, wake: (@Sendable () -> Void)?) {
        self.itemID = itemID
        self.storage = Mutex(EventStorage(wake: wake))
      }

      func push(_ event: SystemTrayEvent) {
        let wake: (@Sendable () -> Void)? = storage.withLock { current in
          guard !current.isDestroyed else { return nil }
          if current.events.count >= MacSystemTrayDriver.ringCapacity {
            current.events.removeFirst()
          }
          current.events.append(event)
          return current.wake
        }
        wake?()
      }
    }

    @MainActor
    private final class TrayItemTarget: NSObject {
      let state: ItemSharedState
      var statusItem: NSStatusItem?

      init(state: ItemSharedState, statusItem: NSStatusItem) {
        self.state = state
        self.statusItem = statusItem
        super.init()
      }

      @objc
      func handleStatusClick(_: Any?) {
        state.push(.clicked(itemID: state.itemID))
      }

      @objc
      func handleMenuItem(_ sender: Any?) {
        guard let item = sender as? NSMenuItem else { return }
        let menuID = (item.representedObject as? String) ?? ""
        state.push(.menuItemSelected(itemID: state.itemID, menuItemID: menuID))
      }

      func apply(spec: SystemTrayItemSpec) {
        guard let statusItem else { return }
        if let button = statusItem.button {
          button.title = spec.title
          button.toolTip = (spec.tooltip?.isEmpty == false) ? spec.tooltip : nil
          var image: NSImage?
          if let symbol = spec.symbolName, !symbol.isEmpty {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: spec.title)
            image?.isTemplate = true
          }
          if image == nil, let rgba = spec.iconRGBA, spec.iconWidth > 0, spec.iconHeight > 0 {
            image = Self.makeImage(fromRGBA: rgba, width: spec.iconWidth, height: spec.iconHeight)
          }
          button.image = image
        }
        applyMenu(spec.menuItems, to: statusItem)
      }

      func removeFromStatusBar() {
        guard let item = statusItem else { return }
        statusItem = nil
        item.menu = nil
        item.button?.target = nil
        item.button?.action = nil
        NSStatusBar.system.removeStatusItem(item)
      }

      private func applyMenu(_ items: [SystemTrayMenuItem], to statusItem: NSStatusItem) {
        guard !items.isEmpty else {
          statusItem.menu = nil
          return
        }
        let menu = NSMenu(title: "")
        menu.autoenablesItems = false
        for spec in items {
          if spec.isSeparator {
            menu.addItem(.separator())
            continue
          }
          let mi = NSMenuItem(
            title: spec.title,
            action: #selector(handleMenuItem(_:)),
            keyEquivalent: ""
          )
          mi.target = self
          mi.isEnabled = spec.isEnabled
          mi.state = spec.isChecked ? .on : .off
          if !spec.id.isEmpty {
            mi.representedObject = spec.id
          }
          menu.addItem(mi)
        }
        statusItem.menu = menu
      }

      private static func makeImage(fromRGBA rgba: [UInt8], width: Int, height: Int) -> NSImage? {
        guard width > 0, height > 0, width <= 256, height <= 256,
          rgba.count == width * height * 4
        else {
          return nil
        }
        guard
          let rep = unsafe NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bitmapFormat: .alphaNonpremultiplied,
            bytesPerRow: width * 4,
            bitsPerPixel: 32
          ),
          let dst = unsafe rep.bitmapData
        else {
          return nil
        }
        rgba.withUnsafeBufferPointer { src in
          if let base = src.baseAddress {
            unsafe dst.update(from: base, count: rgba.count)
          }
        }
        let image = NSImage(size: NSSize(width: 18.0, height: 18.0))
        image.addRepresentation(rep)
        image.isTemplate = false
        return image
      }
    }

    private final class SlotBox: Sendable {
      let state: ItemSharedState
      @MainActor
      private var target: TrayItemTarget?

      @MainActor
      init(state: ItemSharedState, target: TrayItemTarget) {
        self.state = state
        self.target = target
      }

      @MainActor
      func apply(_ spec: SystemTrayItemSpec) {
        target?.apply(spec: spec)
      }

      @MainActor
      func teardown() {
        target?.removeFromStatusBar()
        target = nil
      }
    }

    private let slots = Mutex<[String: SlotBox]>([:])

    package init() {}

    deinit {
      shutdown()
    }

    package func install(spec: SystemTrayItemSpec, wake: (@Sendable () -> Void)?) -> Bool {
      guard !spec.id.isEmpty else { return false }
      remove(id: spec.id)
      let created: SlotBox? =
        MacThread0Trampoline.runIfMainThread {
          _ = NSApplication.shared
          let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
          let shared = ItemSharedState(itemID: spec.id, wake: wake)
          let target = TrayItemTarget(state: shared, statusItem: item)
          item.button?.target = target
          item.button?.action = #selector(TrayItemTarget.handleStatusClick(_:))
          target.apply(spec: spec)
          return SlotBox(state: shared, target: target)
        } ?? nil
      guard let created else { return false }
      let replaced = slots.withLock { current -> SlotBox? in
        let old = current[spec.id]
        current[spec.id] = created
        return old
      }
      if let replaced {
        Self.destroySlot(replaced)
      }
      return true
    }

    package func update(spec: SystemTrayItemSpec) {
      guard let slot = slots.withLock({ $0[spec.id] }) else { return }
      _ = MacThread0Trampoline.runIfMainThread {
        slot.apply(spec)
      }
    }

    package func drainEvents() -> [SystemTrayEvent] {
      let allSlots = slots.withLock { Array($0.values) }
      var output: [SystemTrayEvent] = []
      for slot in allSlots {
        let drained = slot.state.storage.withLock { current -> [SystemTrayEvent] in
          guard !current.events.isEmpty else { return [] }
          var batch: [SystemTrayEvent] = []
          swap(&batch, &current.events)
          return batch
        }
        output.append(contentsOf: drained)
      }
      return output
    }

    package func remove(id: String) {
      guard let removed = slots.withLock({ $0.removeValue(forKey: id) }) else { return }
      Self.destroySlot(removed)
    }

    package func shutdown() {
      let all = slots.withLock { current -> [SlotBox] in
        let list = Array(current.values)
        current.removeAll(keepingCapacity: false)
        return list
      }
      for slot in all {
        Self.destroySlot(slot)
      }
    }

    private static func destroySlot(_ slot: SlotBox) {
      slot.state.storage.withLock { current in
        current.isDestroyed = true
        current.wake = nil
        current.events.removeAll(keepingCapacity: false)
      }
      MacThread0Trampoline.performOnMainThread {
        slot.teardown()
      }
    }
  }
#endif
