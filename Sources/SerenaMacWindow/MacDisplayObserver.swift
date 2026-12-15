#if os(macOS)
  internal import AppKit
  private import SerenaCore
  package import SerenaHostSPI

  /// Owned by one desktop window. AppKit object access and KVO cancellation stay on Thread 0.
  @MainActor
  package final class MacDisplayObserver {
    package nonisolated let initial: AccessibilityDisplayOptions
    package nonisolated let appearance: HostTheme
    private let read: @MainActor () -> (AccessibilityDisplayOptions, HostTheme)
    private let send: @Sendable (HostEvent) -> Void
    private var last: (AccessibilityDisplayOptions, HostTheme)
    private var registrations: [(NotificationCenter, any NSObjectProtocol)] = []
    private var voiceOver: NSKeyValueObservation?
    private var scheme: NSKeyValueObservation?

    package nonisolated static func install(
      send: @escaping @Sendable (HostEvent) -> Void
    ) -> MacDisplayObserver? {
      MacThread0Trampoline.runIfMainThread { MacDisplayObserver(send: send) }
    }

    internal init(
      workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
      read: @escaping @MainActor () -> (AccessibilityDisplayOptions, HostTheme) = snapshot,
      send: @escaping @Sendable (HostEvent) -> Void
    ) {
      self.read = read
      self.send = send
      last = read()
      (initial, appearance) = last
      listen(workspaceCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
      listen(workspaceCenter, NSWorkspace.didWakeNotification, wake: .systemWake)
      listen(workspaceCenter, NSWorkspace.screensDidWakeNotification, wake: .displaysDidWake)
      listen(.default, NSColor.systemColorsDidChangeNotification)
      voiceOver = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
        self?.refresh()
      }
      scheme = NSApplication.shared.observe(\.effectiveAppearance) { [weak self] _, _ in
        self?.refresh()
      }
    }

    isolated deinit {
      for (center, registration) in registrations { center.removeObserver(registration) }
      voiceOver?.invalidate()
      scheme?.invalidate()
    }

    private func listen(
      _ center: NotificationCenter, _ name: Notification.Name, wake: HostEvent? = nil
    ) {
      let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
        if let wake { self?.send(wake) }
        self?.refresh()
      }
      registrations.append((center, token))
    }

    private nonisolated func refresh() {
      MacThread0Trampoline.performOnMainThread { [weak self] in
        guard let self else { return }
        let next = read()
        let previous = last
        last = next
        if next.0 != previous.0 { send(.accessibilityDisplayChange(next.0)) }
        if next.1 != previous.1 { send(.themeChange(next.1)) }
      }
    }

    internal static func snapshot() -> (AccessibilityDisplayOptions, HostTheme) {
      let workspace = NSWorkspace.shared
      let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB).map {
        Color.srgb(
          red: Float($0.redComponent), green: Float($0.greenComponent),
          blue: Float($0.blueComponent), alpha: Float($0.alphaComponent))
      }
      let values = AccessibilityDisplayOptions(
        reducedMotion: workspace.accessibilityDisplayShouldReduceMotion,
        reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
        increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
        voiceOverEnabled: workspace.isVoiceOverEnabled,
        systemAccentColor: accent ?? .blue)
      let match = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
      return (values, match == .darkAqua ? .dark : .light)
    }
  }
#endif
