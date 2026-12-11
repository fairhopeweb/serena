#if os(macOS)
  internal import AppKit
  public import SerenaCore
  public import SerenaHostSPI
  private import Synchronization

  /// Pure-Swift regional click-through monitor tracking pointer motion over a floating panel with
  /// a `weak var targetWindow: NSWindow?` reference and Thread-0-marshaled teardown.
  @safe
  public final class MacInputRegionMonitor: MacInputRegionHandle, Sendable {
    private struct RegionStorage: Sendable {
      var regions: InputRegionRects
      var passThroughDefault: Bool
      var isStopped: Bool = false
      var localMonitor: EventMonitorTokenBox?
      var globalMonitor: EventMonitorTokenBox?
      var closeObserver: NotificationObserverBox?
    }

    @safe
    private final class NotificationObserverBox: @unchecked Sendable {
      private let observer: any NSObjectProtocol

      init(_ observer: any NSObjectProtocol) {
        self.observer = observer
      }

      @MainActor
      func remove() {
        NotificationCenter.default.removeObserver(observer)
      }
    }

    @safe
    private final class WeakWindowBox: @unchecked Sendable {
      @MainActor
      weak var window: NSWindow?

      @MainActor
      init(_ window: NSWindow) {
        self.window = window
      }
    }

    private final class SharedState: Sendable {
      let storage: Mutex<RegionStorage>
      let windowBox: WeakWindowBox

      @MainActor
      init(window: NSWindow, regions: InputRegionRects, passThroughDefault: Bool) {
        self.windowBox = WeakWindowBox(window)
        self.storage = Mutex(
          RegionStorage(regions: regions, passThroughDefault: passThroughDefault)
        )
      }

      @MainActor
      func syncHitTest() {
        let decision: (NSWindow, Bool)? = storage.withLock { current in
          guard !current.isStopped, let win = windowBox.window else { return nil }
          let shouldIgnore: Bool
          if current.regions.isEmpty {
            shouldIgnore = current.passThroughDefault
          } else {
            shouldIgnore = !Self.isCursorInside(current.regions, in: win)
          }
          return (win, shouldIgnore)
        }
        guard let (win, shouldIgnore) = decision else { return }
        if win.ignoresMouseEvents != shouldIgnore {
          win.ignoresMouseEvents = shouldIgnore
        }
      }

      @MainActor
      private static func isCursorInside(_ regions: InputRegionRects, in win: NSWindow) -> Bool {
        let screenPt = NSEvent.mouseLocation
        let winFrame = win.frame
        guard winFrame.contains(screenPt) else { return false }
        let cv = win.contentView
        let bounds = cv?.bounds ?? win.contentRect(forFrameRect: winFrame)
        let winPt = win.convertPoint(fromScreen: screenPt)
        let local = cv?.convert(winPt, from: nil) ?? winPt
        let topY: Float =
          (cv?.isFlipped == true) ? Float(local.y) : Float(bounds.size.height - local.y)
        return regions.contains(x: Float(local.x), y: topY)
      }
    }

    private let state: SharedState

    private init(state: SharedState) {
      self.state = state
    }

    deinit {
      invalidate()
    }

    @MainActor
    internal static func install(
      window: NSWindow,
      regions: InputRegionRects,
      passThroughDefault: Bool
    ) -> MacInputRegionMonitor {
      window.acceptsMouseMovedEvents = true
      let shared = SharedState(
        window: window,
        regions: regions,
        passThroughDefault: passThroughDefault
      )
      let closeObs = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification,
        object: window,
        queue: nil
      ) { _ in
        shared.storage.withLock { $0.isStopped = true }
      }
      let mask: NSEvent.EventTypeMask = [
        .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
      ]
      let local = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
        MainActor.assumeIsolated { shared.syncHitTest() }
        return event
      }.map(EventMonitorTokenBox.init)
      let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { _ in
        MainActor.assumeIsolated { shared.syncHitTest() }
      }.map(EventMonitorTokenBox.init)

      shared.storage.withLock { current in
        current.closeObserver = NotificationObserverBox(closeObs)
        current.localMonitor = local
        current.globalMonitor = global
      }
      shared.syncHitTest()
      return MacInputRegionMonitor(state: shared)
    }

    public func update(
      regions: InputRegionRects,
      passThroughDefault: Bool,
      on window: NativeSurfaceHandle
    ) {
      _ = MacThread0Trampoline.runIfMainThread {
        guard let nsWin = MacThread0Trampoline.checkedNSWindow(from: window) else { return }
        let outcome = state.storage.withLock {
          current -> (active: Bool, oldObserver: NotificationObserverBox?) in
          guard current.localMonitor != nil || current.globalMonitor != nil else {
            return (false, nil)
          }
          current.regions = regions
          current.passThroughDefault = passThroughDefault
          current.isStopped = false
          let prev = current.closeObserver
          current.closeObserver = nil
          return (true, prev)
        }
        guard outcome.active else { return }
        nsWin.acceptsMouseMovedEvents = true
        outcome.oldObserver?.remove()
        state.windowBox.window = nsWin
        let newObs = NotificationCenter.default.addObserver(
          forName: NSWindow.willCloseNotification,
          object: nsWin,
          queue: nil
        ) { [weak state] _ in
          state?.storage.withLock { $0.isStopped = true }
        }
        state.storage.withLock { $0.closeObserver = NotificationObserverBox(newObs) }
        state.syncHitTest()
      }
    }

    public func invalidate() {
      let resources = state.storage.withLock {
        current -> (EventMonitorTokenBox?, EventMonitorTokenBox?, NotificationObserverBox?) in
        current.isStopped = true
        let out = (current.localMonitor, current.globalMonitor, current.closeObserver)
        current.localMonitor = nil
        current.globalMonitor = nil
        current.closeObserver = nil
        return out
      }
      let windowBox = state.windowBox
      MacThread0Trampoline.performOnMainThread {
        windowBox.window = nil
        resources.2?.remove()
        resources.0?.remove()
        resources.1?.remove()
      }
    }
  }
#endif
