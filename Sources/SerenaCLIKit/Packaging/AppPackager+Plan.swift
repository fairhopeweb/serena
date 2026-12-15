extension AppPackager {
  internal static var hostArchLabel: String {
    #if arch(arm64)
      return "aarch64"
    #else
      return "x86_64"
    #endif
  }

  internal static func resolveArtifactPath(
    format: PackageFormat,
    outputDirectory: String,
    productName: String,
    displayName: String,
    version: String = PackageOptions.defaultVersion,
    buildNumber: String = PackageOptions.defaultBuildNumber
  ) -> String {
    let filename: String
    switch format {
    case .singleBinary:
      #if os(Windows)
        filename = WindowsPackager.windowsExecutableFileName(for: productName)
      #else
        filename = productName
      #endif
    case .app:
      filename = "\(displayName).app"
    case .dmg:
      filename = "\(displayName).dmg"
    case .pkg:
      filename = "\(displayName).pkg"
    case .tarball:
      filename = "\(displayName)-linux-\(Self.hostArchLabel).tar.gz"
    case .appImage:
      filename = "\(displayName)-\(Self.hostArchLabel).AppImage"
    case .deb:
      let debName = PackageArtifacts.sanitizeDebianPackageName(productName)
      let debVer = PackageArtifacts.sanitizeDebianVersion(version)
      filename = "\(debName)_\(debVer)_\(LinuxPackager.debianArchLabel).deb"
    case .rpm:
      let rpmName = PackageArtifacts.sanitizeRPMName(productName)
      let rpmVer = PackageArtifacts.sanitizeRPMVersion(version)
      let rpmRel = PackageArtifacts.sanitizeRPMVersion(buildNumber)
      filename = "\(rpmName)-\(rpmVer)-\(rpmRel).\(LinuxPackager.rpmArchLabel).rpm"
    case .flatpak:
      filename = "\(productName)-flatpak"
    case .portableWin:
      filename = "\(displayName)-windows-\(WindowsPackager.windowsArchLabel)"
    case .msix:
      filename = "\(productName)-msix"
    case .installerWin:
      filename = "\(productName)-windows-installer"
    }
    return PackageFileSystem.joinPath(outputDirectory, filename)
  }

  internal static func buildDryRunPlan(for context: ResolvedPackageContext) -> [String] {
    let options = context.options
    var plan: [String] = []

    if let prebuilt = options.prebuiltBinaryPath {
      plan.append("Use prebuilt executable at '\(prebuilt)'")
    } else if options.universal {
      let traitSuffix = Self.describeBuildFlags(for: options, includePlatformFlags: false)
      plan.append(
        "Build universal macOS release binary '\(context.productName)' "
          + "(arm64-apple-macosx + x86_64-apple-macosx)\(traitSuffix) and combine with lipo"
      )
    } else {
      let suffix = Self.describeBuildFlags(for: options, includePlatformFlags: true)
      plan.append(
        "Build release product '\(context.productName)' from '\(options.packagePath)'\(suffix)"
      )
    }

    plan.append(contentsOf: Self.formatSpecificDryRunSteps(for: context))
    return plan
  }

  private static func describeBuildFlags(
    for options: PackageOptions,
    includePlatformFlags: Bool
  ) -> String {
    var flags: [String] = []
    if options.disableDefaultTraits {
      flags.append("--disable-default-traits")
    }
    if !options.traits.isEmpty {
      flags.append("--traits \(options.traits.joined(separator: ","))")
    }
    if includePlatformFlags {
      if options.staticSwiftStdlib {
        flags.append("--static-swift-stdlib")
      }
      if options.guiSubsystem {
        flags.append("/SUBSYSTEM:WINDOWS")
      }
    }
    return flags.isEmpty ? "" : " (\(flags.joined(separator: ", ")))"
  }

  private static func formatSpecificDryRunSteps(for context: ResolvedPackageContext) -> [String] {
    switch context.options.format {
    case .singleBinary:
      return Self.singleBinaryDryRunSteps(for: context)
    case .app, .dmg, .pkg:
      return Self.macOSDryRunSteps(for: context)
    case .tarball, .appImage, .deb, .rpm, .flatpak:
      return Self.linuxDryRunSteps(for: context)
    case .portableWin, .msix, .installerWin:
      return Self.windowsDryRunSteps(for: context)
    }
  }

  private static func singleBinaryDryRunSteps(for context: ResolvedPackageContext) -> [String] {
    let options = context.options
    var steps: [String] = ["Stage single executable to '\(context.artifactPath)'"]
    if options.strip {
      steps.append("Strip non-global symbols from executable")
    }
    if options.sign != .none {
      steps.append("Sign executable (\(Self.describeSignMode(options.sign)))")
    }
    if options.verify {
      steps.append("Audit dynamic linkage purity and verify signature")
    }
    return steps
  }

  private static func macOSDryRunSteps(for context: ResolvedPackageContext) -> [String] {
    let options = context.options
    var steps: [String] = [
      "Stage macOS bundle '\(context.displayName).app' "
        + "(Info.plist, PkgInfo, AppIcon.icns, Contents/MacOS/\(context.productName))"
    ]
    if let mergePath = options.infoPlistPath {
      steps.append("Merge custom Info.plist overrides from '\(mergePath)'")
    }
    if let catalog = options.assetCatalogPath {
      steps.append(
        "Compile asset catalog '\(catalog)' into Contents/Resources/Assets.car via actool"
      )
    }
    if let masProfile = options.masProfilePath {
      steps.append(
        "Embed Mac App Store provisioning profile '\(masProfile)' and verify app-sandbox"
      )
    }
    for framework in options.manifest?.embeddedFrameworks ?? [] {
      steps.append("Embed framework '\(framework)' and audit nested Mach-O code")
    }
    for resource in options.manifest?.stagedResources ?? [] {
      steps.append("Stage '\(resource.source)' in Contents/Resources/\(resource.destination)")
    }
    for helper in options.manifest?.helperBinaries ?? [] {
      switch helper.signing {
      case .signWithEntitlements(let path):
        steps.append("Sign '\(helper.destination)' with entitlements '\(path)'")
      case .preserveUpstreamSignature(let team):
        steps.append("Verify '\(helper.destination)' preserves team '\(team)'")
      }
    }
    if options.strip {
      steps.append("Strip Mach-O binary via strip -x")
    }
    steps.append("Audit otool -L and embed any non-OS dylibs into Contents/Frameworks/")
    if options.universal {
      steps.append("Verify arm64 + x86_64 slices across app and embedded code via lipo -info")
    }
    if options.sign != .none {
      steps.append("Code-sign bundle inside-out (\(Self.describeSignMode(options.sign)))")
    }
    if options.verify {
      steps.append("Audit Mach-O dependencies, SDK stamps and individual code signatures")
    }
    steps.append(contentsOf: Self.macOSDistributionDryRunSteps(for: context))
    return steps
  }

  private static func macOSDistributionDryRunSteps(
    for context: ResolvedPackageContext
  ) -> [String] {
    let options = context.options
    var steps: [String] = []
    if options.format == .dmg {
      if options.manifest?.dmgLayout != nil {
        steps.append("Write Finder layout to .DS_Store")
      }
      steps.append(
        "Stage .VolumeIcon.icns + /Applications symlink and create compressed UDZO disk image "
          + "'\(context.artifactPath)' via hdiutil, retaining '\(context.displayName).app'"
      )
    } else if options.format == .pkg {
      steps.append("Build non-relocatable component package via pkgbuild (--component-plist)")
      let signNote = options.installerSignIdentity.map { " signed with '\($0)'" } ?? ""
      steps.append("Wrap product archive '\(context.artifactPath)' via productbuild\(signNote)")
    }
    if options.notarizing {
      let outputs = options.format == .dmg ? " and '\(context.displayName).app'" : ""
      steps.append(
        "Submit '\(context.artifactPath)' once via notarytool, staple and validate "
          + "'\(context.artifactPath)'\(outputs)"
      )
    }
    return steps
  }

  private static func linuxDryRunSteps(for context: ResolvedPackageContext) -> [String] {
    let options = context.options
    var steps: [String] = []
    switch options.format {
    case .tarball, .appImage:
      steps.append(
        "Stage Linux AppDir '\(context.displayName).AppDir' (AppRun, "
          + "\(context.bundleIdentifier).desktop, AppStream metainfo, hicolor 16..512 icons)"
      )
    case .deb:
      steps.append(
        "Stage Linux /usr tree (binary, .desktop, AppStream metainfo, hicolor 16..512 icons)"
      )
    case .rpm:
      steps.append(
        "Stage RPM SOURCES tree and render '\(context.productName).spec' "
          + "(binary, .desktop, AppStream metainfo, hicolor 16..512 icons)"
      )
    case .flatpak:
      steps.append(
        "Stage Flatpak bundle directory '\(context.artifactPath)' (\(context.bundleIdentifier)"
          + ".json, .desktop, AppStream metainfo, hicolor 16..512 icons)"
      )
    default:
      break
    }
    if options.strip {
      steps.append("Strip ELF binary via strip --strip-unneeded")
    }
    if options.verify {
      steps.append("Audit dynamic dependencies via ldd")
    }
    switch options.format {
    case .tarball:
      steps.append("Archive AppDir into '\(context.artifactPath)' via tar -czf")
    case .appImage:
      steps.append("Build AppImage '\(context.artifactPath)' via appimagetool")
    case .deb:
      steps.append(
        "Encode pure-Swift Debian archive '\(context.artifactPath)' "
          + "(debian-binary, control.tar.gz, data.tar.gz)"
      )
    case .rpm:
      steps.append("Build RPM package '\(context.artifactPath)' via rpmbuild -bb")
    default:
      break
    }
    return steps
  }

  private static func windowsDryRunSteps(for context: ResolvedPackageContext) -> [String] {
    let options = context.options
    var steps: [String] = []
    switch options.format {
    case .portableWin:
      steps.append(
        "Stage Windows portable directory '\(context.artifactPath)' "
          + "with PerMonitorV2 HiDPI manifest, multi-size .ico, and .rc script"
      )
    case .msix:
      steps.append(
        "Stage Windows MSIX directory '\(context.artifactPath)' (AppxManifest.xml, Assets/ logos, "
          + "HiDPI manifest) and pack via makeappx.exe when available"
      )
    case .installerWin:
      steps.append(
        "Stage Windows installer directory '\(context.artifactPath)' (.iss, .nsi, multi-size .ico, "
          + ".rc, HiDPI manifest) and invoke iscc/makensis when available"
      )
    default:
      break
    }
    if case .identity(let cert) = options.sign {
      steps.append(
        "Authenticode-sign executable via signtool.exe (\(cert), RFC 3161 \(options.timestampURL))"
      )
    }
    if options.verify {
      steps.append("Verify staged executable, COFF DLL imports, and sidecar HiDPI manifest")
    }
    return steps
  }

  private static func describeSignMode(_ mode: CodeSignMode) -> String {
    switch mode {
    case .none:
      return "none"
    case .adHoc:
      return "ad-hoc '-'"
    case .localDevelopment(let id):
      return "local identity '\(id)'"
    case .identity(let id):
      return "identity '\(id)'"
    }
  }
}
