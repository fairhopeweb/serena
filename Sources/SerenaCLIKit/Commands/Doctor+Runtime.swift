private import SerenaCore
private import SerenaRender

extension Doctor {
  /// A CLI process cannot infer the linked traits, live video driver, or adapter of another app.
  static func runtimeChecks(in packagePath: String = ".") -> [DoctorCheck] {
    let backend = SerenaConfiguration.trimmedString(forKey: "serena.gpu.backend")
    let driver =
      SerenaConfiguration.trimmedString(forKey: "SDL_VIDEO_DRIVER")
      ?? SerenaConfiguration.trimmedString(forKey: "SDL_VIDEODRIVER")
    var checks = [backendCheck(backend), driverCheck(driver)]
    for key in ["SERENA_SDL3_LIB", "SERENA_WEBGPU_LIB", "SERENA_ACCESSKIT_LIB"] {
      guard let path = SerenaConfiguration.environmentVariable(key), !path.isEmpty else { continue }
      let isPath = path.contains("/") || path.contains("\\")
      let resolved = SerenaAppManifest.resolveRelativePath(path, baseDirectory: packagePath)
      if isPath && !PackageFileSystem.isRegularFile(at: resolved)
        && !PackageFileSystem.isDirectory(at: resolved)
      {
        checks.append(
          .init(
            "dependencies.\(key)", .warning, "\(key) points to a missing path.",
            remedy: "Correct the path or unset \(key) to use library discovery."
          ))
      } else {
        checks.append(.init("dependencies.\(key)", .info, "\(key) configured; library not loaded."))
      }
    }
    checks.append(
      .init(
        "runtime", .info,
        "Driver and backend settings only; app traits, display, and GPU availability not tested.",
        remedy: "Launch a live window and verify the active backend in the running app."
      ))
    return checks
  }

  static func backendCheck(_ value: String?) -> DoctorCheck {
    switch GPUBackendPreference.parse(value) {
    case .automatic:
      if let value, !["auto", "automatic"].contains(value.lowercasedASCII()) {
        return .init(
          "backend", .warning, "Unrecognized SERENA_GPU_BACKEND; falling back to automatic.",
          remedy: "Unset SERENA_GPU_BACKEND or select auto, metal, wgpu, or ref."
        )
      }
      #if os(macOS)
        return .init("backend", .info, "Automatic: Metal if enabled, then WebGPU, then SerenaRef.")
      #else
        return .init("backend", .info, "Automatic: WebGPU, then SerenaRef.")
      #endif
    case .reference:
      return .init("backend", .info, "SerenaRef requested; hardware rendering disabled.")
    case .wgpu:
      return .init(
        "backend", .info, "WebGPU requested; requires BundledWGPU or a compatible WebGPU library."
      )
    case .metal:
      #if os(macOS)
        return .init("backend", .info, "Metal requested; requires the SerenaMetal trait.")
      #else
        return .init(
          "backend", .error, "Metal is unsupported on \(AppPackager.hostName).",
          remedy: "Unset SERENA_GPU_BACKEND or select wgpu or ref."
        )
      #endif
    }
  }

  static func driverCheck(_ value: String?) -> DoctorCheck {
    #if os(macOS)
      let supported = ["cocoa"]
    #elseif os(Windows)
      let supported = ["windows"]
    #else
      let supported = ["wayland", "x11"]
    #endif
    let drivers = value?.lowercasedASCII().split(separator: ",").map(String.init) ?? []
    #if os(macOS)
      let known = supported
    #else
      let known = supported + ["dummy"]
    #endif
    if let value, !drivers.contains(where: known.contains) {
      return .init(
        "driver", .warning, "SDL_VIDEO_DRIVER=\(value) cannot service the live desktop loop.",
        remedy: "Unset SDL_VIDEO_DRIVER or select \(supported.joined(separator: " or "))."
      )
    }
    let automatic = "automatic (host defaults: \(supported.joined(separator: ", ")))"
    let selection = drivers.isEmpty ? automatic : drivers.joined(separator: ",")
    #if os(Linux)
      let wayland = SerenaConfiguration.trimmedString(forKey: "WAYLAND_DISPLAY") != nil
      let x11 = SerenaConfiguration.trimmedString(forKey: "DISPLAY") != nil
      let candidates = drivers.isEmpty ? supported : drivers
      if candidates.allSatisfy({ ($0 == "wayland" && !wayland) || ($0 == "x11" && !x11) }) {
        return .init(
          "driver", .warning, "SDL3 (\(selection)): no matching display variable set.",
          remedy: "Check WAYLAND_DISPLAY or DISPLAY, or use SDL_VIDEO_DRIVER=dummy for headless CI."
        )
      }
    #endif
    return .init("driver", .info, "SDL3 video driver preference: \(selection).")
  }
}
