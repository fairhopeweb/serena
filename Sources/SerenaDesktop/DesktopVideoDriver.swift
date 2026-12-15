private import SerenaCore
private import SerenaHost
internal import SerenaHostSPI

extension DesktopMainLoopPlatform {
  private static var liveDrivers: [String] {
    #if os(macOS)
      // SDL's dummy wait does not service AppKit or the Swift main queue.
      ["cocoa"]
    #elseif os(Windows)
      ["windows", "dummy"]
    #elseif os(Linux)
      ["x11", "wayland", "dummy"]
    #else
      []
    #endif
  }

  /// SDL can try a list of drivers. Reject a wholly incompatible request before the app
  /// factory runs, then check the actual driver on each open, including injected hosts.
  static func validateRequestedDriver(_ requested: String?) throws(DesktopAppError) {
    let environment =
      SerenaConfiguration.environmentVariable("SDL_VIDEO_DRIVER")
      ?? SerenaConfiguration.environmentVariable("SDL_VIDEODRIVER")
    guard !liveDrivers.isEmpty else { return }
    for case let configured? in [requested, environment] where !configured.isEmpty {
      let candidates = configured.lowercased().split(separator: ",")
      guard candidates.contains(where: { liveDrivers.contains(String($0)) }) else {
        throw incompatibleDriver(configured)
      }
    }
  }

  static func validateDriver(of host: any LiveWindowHost) throws(DesktopAppError) {
    guard let sdl = host as? SDL3WindowHost, !liveDrivers.isEmpty else { return }
    guard liveDrivers.contains(sdl.videoDriverName) else {
      throw incompatibleDriver(sdl.videoDriverName)
    }
  }

  private static func incompatibleDriver(_ driver: String) -> DesktopAppError {
    .invalidConfiguration(
      "[\(name)/\(driver)] This video driver cannot service the desktop event loop. "
        + "Set SDL_VIDEO_DRIVER to a supported driver (\(liveDrivers.joined(separator: ", "))).")
  }
}
