#if os(macOS)
  private import AppKit
  private import Darwin
  private import SerenaCore
  private import SerenaDesktop
  private import SerenaHost
  private import SerenaHostSPI
  private import SerenaMacWindow
  private import SerenaUI
  private import Synchronization

  private struct DockApp: App {
    var body: some Scene {
      Window("Workspace", width: 180, height: 140) { Text("Primary") }
        .keepAliveWhenAllWindowsClosed()
      Settings { Text("Settings") }
    }
  }

  enum MacLifecycleProbe {
    @MainActor
    static func exerciseDock() throws {
      let controller = DesktopAppController()
      let opened = Mutex<[SDL3WindowHost]>([])
      let hooks = DesktopLoopHooks(onWindowBootstrap: { handle in
        guard let window = handle.host as? SDL3WindowHost else {
          preconditionFailure("Missing SDL host")
        }
        opened.withLock { $0.append(window) }
      })
      let stats = try DesktopAppLauncher.run(
        makeApp: { DockApp() },
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, visible: false, videoDriverOverride: "cocoa",
          enableAccessibility: false),
        hooks: hooks, controller: controller,
        onWindowsReady: { handles in
          guard let first = handles.first, let host = first.host as? SDL3WindowHost else {
            preconditionFailure("Missing initial SDL host")
          }
          let setPolicy = await first.appHost.environment.setActivationPolicy
          for policy in [AppActivationPolicy.accessory, .regular] {
            await setPolicy(policy)
            while try await MainThreadBridge.runAsync({
              NSApplication.shared.activationPolicy()
                != (policy == .accessory ? .accessory : .regular)
            }) {
              try await Task.sleep(for: .milliseconds(5))
            }
          }
          try await MainThreadBridge.runAsync {
            guard let handle = host.nativeWindowHandle,
              let window = NSApplication.shared.windows.first(where: {
                UInt(bitPattern: ObjectIdentifier($0)) == handle.bitPattern
              })
            else { preconditionFailure("Missing Cocoa window") }
            host.bringToFront(unhide: false, deminiaturize: false)
            precondition(!host.windowState.isVisible && !window.isVisible)
            host.bringToFront(unhide: true, deminiaturize: true)
            precondition(host.windowState.isVisible && window.isVisible)
            window.performClose(nil)
          }
          while host.windowState.isOpen { try await Task.sleep(for: .milliseconds(5)) }
          let accepted = MainThreadBridge.run {
            let app = NSApplication.shared
            precondition(app.activationPolicy() == .regular)
            precondition(MacApplicationSession.isInstalled)
            _ = app.delegate?.applicationShouldHandleReopen?(app, hasVisibleWindows: false)
          }
          precondition(accepted)
          while opened.withLock({ $0.count }) < 2 { try await Task.sleep(for: .milliseconds(5)) }
          let second = opened.withLock { $0[1] }
          precondition(second.pushQuitEvent())
        })
      precondition(stats.windowsOpened == 2)
      precondition(controller.isStopRequested)
      precondition(opened.withLock { $0.allSatisfy { !$0.windowState.isOpen } })
      precondition(!MacApplicationSession.isInstalled)
    }

    @MainActor
    private final class Editor: NSResponder {
      var count = 0

      override func selectAll(_ sender: Any?) { count += 1 }
    }

    @MainActor
    private final class Watcher: NSObject {
      nonisolated let center = Mutex<NativeMenuCenter?>(nil)

      private func checkEditors(in bar: NSMenu) {
        guard let edit = bar.item(withTitle: "Edit")?.submenu,
          let driver = center.withLock({ $0?.driver })
        else { preconditionFailure("Missing Edit menu or driver") }
        let select = edit.indexOfItem(withTitle: "Select All")
        precondition(select >= 0)
        // AppKit's link is unretained. Keep both responders alive through restoration.
        let prior = unsafe NSApp.nextResponder
        let editor = Editor()
        withExtendedLifetime((prior, editor)) {
          unsafe NSApp.nextResponder = editor
          defer { unsafe NSApp.nextResponder = prior }
          edit.performActionForItem(at: select)
          precondition(editor.count == 1 && driver.drainEvents().isEmpty)
        }
        edit.performActionForItem(at: select)
        precondition(driver.drainEvents() == [.itemSelected(id: NativeMenuRole.selectAll.id)])
        // Leave a selection for the Serena pump to deliver after native tracking returns.
        edit.performActionForItem(at: select)
      }

      let controller = DesktopAppController()
      var observed = false

      @objc func tracking(_ note: Notification) {
        guard let menu = note.object as? NSMenu,
          menu.item(withTitle: "Serena Popup Probe") != nil
        else { return }
        precondition(Thread.isMainThread)
        precondition(MainThreadBridge.currentSession == nil)
        observed = true
        guard let bar = NSApp.mainMenu, let services = NSApp.servicesMenu,
          let windows = NSApp.windowsMenu, let help = NSApp.helpMenu
        else { preconditionFailure("Missing main menu registrations") }
        precondition(bar.item(withTitle: "Window")?.submenu === windows)
        precondition(bar.item(withTitle: "Help")?.submenu === help)
        let children = bar.items.compactMap(\.submenu).flatMap(\.items)
        precondition(children.contains(where: { $0.submenu === services }))
        let view = bar.item(withTitle: "View")?.submenu
        let command = view?.items.first { $0.action == #selector(NSWindow.toggleFullScreen(_:)) }
        precondition(command != nil)

        checkEditors(in: bar)
        let cancel: @MainActor () -> Void = { menu.cancelTracking() }
        RunLoop.main.perform(inModes: [.eventTracking, .default]) {
          precondition(MainThreadBridge.currentSession == nil)
          MainActor.assumeIsolated { cancel() }
        }
      }
    }

    @MainActor
    static func exerciseMenu() throws {
      let watcher = Watcher()
      let selected = Mutex(false)
      let delivered = Mutex(false)
      let notifications = NotificationCenter.default
      notifications.addObserver(
        watcher, selector: #selector(Watcher.tracking(_:)),
        name: NSMenu.didBeginTrackingNotification, object: nil)
      defer { notifications.removeObserver(watcher) }
      let hooks = DesktopLoopHooks(onPrimaryHostReady: { host, _ in
        precondition(pthread_main_np() == 0)
        precondition(MainThreadBridge.currentSession != nil)
        let center = host.environment.nativeMenus
        watcher.center.withLock { $0 = center }
        center.setEventObserver { event in
          guard event == .itemSelected(id: NativeMenuRole.selectAll.id) else { return }
          precondition(MainThreadBridge.currentSession != nil)
          delivered.withLock { $0 = true }
          watcher.controller.requestStop()
        }
        let accepted = host.environment.showContextMenu(at: SIMD2(12, 12)) {
          CommandMenuItem("Serena Popup Probe") { selected.withLock { $0 = true } }
        }
        precondition(accepted)
      })
      let stats = try DesktopAppLauncher.runSingleWindow(
        title: "Serena Menu Probe", width: 210, height: 112,
        options: DesktopLaunchOptions(
          preferNativeWebGPU: false, enableAccessibility: false, maxDurationSeconds: 8),
        hooks: hooks, controller: watcher.controller
      ) { Text("Popup probe") }
      precondition(stats.windowsOpened == 1)
      precondition(watcher.observed && !selected.withLock({ $0 }))
      precondition(delivered.withLock { $0 })
    }
  }
#endif
