/// Application and scene foreground/background lifecycle phase exposed via
/// `@Environment(\.scenePhase)`.
@frozen
public enum ScenePhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case active = 0
  case inactive = 1
  case background = 2
}

/// Device form-factor tier exposed via `@Environment(\.deviceClass)` for adaptive layouts.
@frozen
public enum DeviceClass: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case desktop = 0
  case tablet = 1
  case phone = 2
  case tv = 3

  /// Platform default device class for the current compilation target.
  public static var currentDefault: DeviceClass {
    #if os(tvOS)
      return .tv
    #elseif os(iOS) || os(Android)
      return .phone
    #else
      return .desktop
    #endif
  }
}
