#if os(macOS)
  private import AppKit
  private import SerenaMacWindow

  @safe
  package enum MacAccessibilityAnnouncement {
    package static func post(_ text: String, priority: Int) {
      MacThread0Trampoline.performOnMainThread {
        unsafe NSAccessibility.post(
          element: NSApplication.shared, notification: .announcementRequested,
          userInfo: [.announcement: text, .priority: priority])
      }
    }
  }
#endif
