extension Doctor {
  /// Check the chosen format's default build, strip, sign and verification steps.
  static func packagingChecks(_ options: PackageOptions) async -> [DoctorCheck] {
    let format = options.format
    guard supportedFormats.contains(format) else {
      return [
        .init(
          "packaging", .error, "Cannot build \(format.rawValue) on \(AppPackager.hostName).",
          remedy: "Use --format \(PackageFormat.hostDefault.rawValue) or build on the target OS."
        )
      ]
    }
    var checks = [DoctorCheck("packaging", .pass, "Host supports \(format.rawValue).")]
    for tool in requiredTools(options) {
      if await PackageCommandRunner.isAvailable(tool) {
        checks.append(.init("packaging.\(tool)", .pass, "Found \(tool) on PATH."))
      } else {
        checks.append(
          .init(
            "packaging.\(tool)", .error, "\(format.rawValue) requires \(tool).",
            remedy: "Install \(tool) and add its executable directory to PATH."
          )
        )
      }
    }
    checks += assetChecks(options)
    #if os(macOS)
      if format != .singleBinary, let catalog = options.assetCatalogPath,
        PackageFileSystem.isDirectory(at: catalog),
        await DoctorProbe.run("xcrun", ["--find", "actool"], in: options.packagePath).output == nil
      {
        checks.append(
          .init(
            "packaging.actool", .error, "Cannot find actool for the asset catalog.",
            remedy: "Select a full Xcode installation using xcode-select."
          ))
      }
    #endif
    #if os(Windows)
      if let coff = await windowsCOFFAuditCheck(options) {
        checks.append(coff)
      }
      if format == .msix, !(await PackageCommandRunner.isAvailable("makeappx.exe")) {
        checks.append(
          .init(
            "packaging.msix", .warning, "Only the MSIX directory will be staged.",
            remedy: "Install makeappx.exe from the Windows SDK to create an MSIX archive."
          ))
      }
      if format == .installerWin, !(await PackageCommandRunner.isAvailable("iscc")),
        !(await PackageCommandRunner.isAvailable("makensis"))
      {
        checks.append(
          .init(
            "packaging.installer", .warning, "Only installer sources will be staged.",
            remedy: "Install Inno Setup or NSIS and put iscc or makensis on PATH."
          ))
      }
    #endif
    return checks
  }

  static func windowsCOFFAuditCheck(
    _ options: PackageOptions,
    isAvailable: (String) async -> Bool = PackageCommandRunner.isAvailable
  ) async -> DoctorCheck? {
    guard [.portableWin, .msix, .installerWin].contains(options.format) else {
      return nil
    }
    if await isAvailable("llvm-readobj") {
      return .init("packaging.coff", .pass, "Found llvm-readobj on PATH.")
    }
    if await isAvailable("dumpbin") {
      return .init("packaging.coff", .pass, "Found dumpbin on PATH.")
    }
    return .init(
      "packaging.coff", .error,
      "\(options.format.rawValue) runtime staging requires llvm-readobj or dumpbin.",
      remedy: "Install LLVM or Visual Studio Build Tools and put llvm-readobj or dumpbin on PATH."
    )
  }

  static func assetChecks(_ options: PackageOptions) -> [DoctorCheck] {
    var files: [(String, String?)] = []
    if options.format != .singleBinary {
      files.append(("icon", options.iconPath))
      #if os(macOS)
        files.append(("infoPlistMerge", options.infoPlistPath))
        files.append(("masProfile", options.masProfilePath))
        files.append(("assetCatalog", options.assetCatalogPath))
        for (index, source) in (options.manifest?.embeddedFrameworks ?? []).enumerated() {
          files.append(("embeddedFrameworks[\(index)]", source))
        }
        for (index, helper) in (options.manifest?.helperBinaries ?? []).enumerated() {
          files.append(("helperBinaries[\(index)].source", helper.source))
          if case .signWithEntitlements(let path) = helper.signing {
            files.append(("helperBinaries[\(index)].entitlements", path))
          }
        }
        for (index, resource) in (options.manifest?.stagedResources ?? []).enumerated() {
          if !PackageFileSystem.isDirectory(at: resource.source) {
            files.append(("stagedResources[\(index)].source", resource.source))
          }
        }
        if options.format == .dmg {
          files.append(("dmgLayout.backgroundImage", options.manifest?.dmgLayout?.backgroundImage))
        }
      #endif
    }
    #if os(macOS)
      files.append(("entitlements", options.entitlementsPath))
    #endif
    return files.compactMap { key, path in
      #if os(macOS)
        if key == "entitlements", options.masProfilePath != nil, options.format != .singleBinary {
          guard let path, PackageFileSystem.isRegularFile(at: path),
            let bytes = try? PackageFileSystem.readBytes(at: path),
            let xml = String(validating: bytes, as: UTF8.self),
            (try? PackageArtifacts.entitlementsContainAppSandbox(xml)) == true
          else {
            return .init(
              "packaging.entitlements", .error, "masProfile requires sandbox entitlements.",
              remedy: "Set entitlements to an XML plist with com.apple.security.app-sandbox = true."
            )
          }
          return nil
        }
      #endif
      guard let path else { return nil }
      let directory = key == "assetCatalog" || key.hasPrefix("embeddedFrameworks[")
      let found =
        directory
        ? PackageFileSystem.isDirectory(at: path) : PackageFileSystem.isRegularFile(at: path)
      guard !found else { return nil }
      return .init(
        "packaging.\(key)", .error, "Missing \(directory ? "directory" : "file"): \(path).",
        remedy: "Correct the \(key) path relative to the manifest or remove that key."
      )
    }
  }

  static var supportedFormats: [PackageFormat] {
    #if os(macOS)
      [.singleBinary, .app, .dmg, .pkg]
    #elseif os(Windows)
      [.singleBinary, .portableWin, .msix, .installerWin]
    #else
      [.singleBinary, .tarball, .appImage, .deb, .rpm, .flatpak]
    #endif
  }

  static func requiredTools(_ options: PackageOptions) -> [String] {
    #if os(macOS)
      var tools = ["strip", "otool", "codesign"]
      if options.format == .dmg { tools.append("hdiutil") }
      if options.format == .pkg {
        tools += ["pkgbuild", "productbuild"]
        if options.installerSignIdentity != nil { tools.append("pkgutil") }
      }
      if options.format != .singleBinary { tools += ["xcrun", "install_name_tool"] }
      if options.universal || options.manifest?.helperBinaries?.isEmpty == false {
        tools.append("lipo")
      }
      if options.notarizing {
        tools.append("spctl")
        if options.format == .app { tools.append("ditto") }
      }
      return tools
    #elseif os(Linux)
      var tools = ["strip", "ldd"]
      if !options.staticSwiftStdlib && options.format != .singleBinary {
        tools += ["swiftc", "readelf", "nm"]
      }
      switch options.format {
      case .tarball: tools.append("tar")
      case .appImage: tools.append("appimagetool")
      case .rpm: tools.append("rpmbuild")
      default: break
      }
      return tools
    #elseif os(Windows)
      return Self.windowsRuntimeTools(options)
    #else
      return []
    #endif
  }

  static func windowsRuntimeTools(_ options: PackageOptions) -> [String] {
    guard [.portableWin, .msix, .installerWin].contains(options.format) else { return [] }
    if let path = options.prebuiltBinaryPath,
      let image = try? WindowsPackager.windowsImage(at: path),
      !WindowsPackager.usesWindowsMainLoop(image)
    {
      return []
    }
    return ["certutil.exe"]
  }
}
