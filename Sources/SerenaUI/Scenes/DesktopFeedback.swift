#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

/// A label on the application's Dock or taskbar icon. Numeric counts work across desktops.
public struct AppBadge: Sendable {
  private let update: @Sendable (String?) -> Void

  public init(_ update: @escaping @Sendable (String?) -> Void) {
    self.update = update
  }

  /// Pass nil or an empty label to clear the badge.
  public func setBadge(_ label: String?) {
    guard let label, !label.isEmpty else { return update(nil) }
    guard !label.utf8.contains(0) else { return }
    update(label)
  }
}

/// Short interface sounds. Headless hosts and desktops without a sound driver stay silent.
public struct SoundEffects: Sendable {
  private let playFile: @Sendable (URL) -> Void
  private let playAlert: @Sendable () -> Void

  public init(
    play: @escaping @Sendable (URL) -> Void,
    beep: @escaping @Sendable () -> Void
  ) {
    playFile = play
    playAlert = beep
  }

  /// Enqueue a local CAF, AIFF, or WAV file for playback at the user's alert volume.
  public func play(_ url: URL) {
    guard url.isFileURL, url.host?.isEmpty != false || url.host?.lowercased() == "localhost",
      !url.absoluteString.contains("%00"),
      ["caf", "aiff", "wav"].contains(url.pathExtension.lowercased())
    else { return }
    playFile(url)
  }

  /// Request the user's preferred alert sound.
  public func beep() {
    playAlert()
  }
}

private struct AppBadgeKey: EnvironmentKey {
  static let defaultValue = AppBadge { _ in }
}

private struct SoundEffectsKey: EnvironmentKey {
  static let defaultValue = SoundEffects(play: { _ in }, beep: {})
}

extension EnvironmentValues {
  public var appBadge: AppBadge {
    get { self[AppBadgeKey.self] }
    set { self[AppBadgeKey.self] = newValue }
  }

  public var soundEffects: SoundEffects {
    get { self[SoundEffectsKey.self] }
    set { self[SoundEffectsKey.self] = newValue }
  }
}
