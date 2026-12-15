#if os(macOS)
  private import AppKit
  package import SerenaHostSPI
  private import SerenaMacWindow

  /// Synchronous writes from the desktop event pump. Preserve a host application's label.
  @MainActor
  package final class MacAppBadge: AppBadgeDriver {
    private var original: String?
    private var installed = false

    package nonisolated init() {}

    package nonisolated func setBadge(_ label: String?) {
      MacThread0Trampoline.performOnMainThread { [self] in
        let tile = NSApplication.shared.dockTile
        if !installed {
          original = tile.badgeLabel
          installed = true
        }
        tile.badgeLabel = label
      }
    }

    package nonisolated func shutdown() {
      MacThread0Trampoline.performOnMainThread { [self] in
        guard installed else { return }
        NSApplication.shared.dockTile.badgeLabel = original
        installed = false
      }
    }
  }
#endif
