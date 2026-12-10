extension AppPackager {
  internal static var hostArchLabel: String {
    #if arch(arm64)
      return "aarch64"
    #else
      return "x86_64"
    #endif
  }

  internal static var windowsArchLabel: String {
    #if arch(arm64)
      return "arm64"
    #else
      return "x86_64"
    #endif
  }

  internal static func resolveArtifactPath(
    format: PackageFormat,
    outputDirectory: String,
    productName: String,
    displayName: String
  ) -> String {
    let filename: String
    switch format {
    case .singleBinary:
      #if os(Windows)
        filename =
          productName.lowercased().hasSuffix(".exe") ? productName : "\(productName).exe"
      #else
        filename = productName
      #endif
    case .app:
      filename = "\(displayName).app"
    case .dmg:
      filename = "\(displayName).dmg"
    case .tarball:
      filename = "\(displayName)-linux-\(Self.hostArchLabel).tar.gz"
    case .appImage:
      filename = "\(displayName)-\(Self.hostArchLabel).AppImage"
    case .portableWin:
      filename = "\(displayName)-windows-\(Self.windowsArchLabel)"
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
    let options = context.options
    var steps: [String] = []

    switch options.format {
    case .singleBinary:
      steps.append("Stage single executable to '\(context.artifactPath)'")
      if options.strip {
        steps.append("Strip non-global symbols from executable")
      }
      if options.sign != .none {
        steps.append("Sign executable (\(Self.describeSignMode(options.sign)))")
      }
      if options.verify {
        steps.append("Audit dynamic linkage purity and verify signature")
      }
    case .app, .dmg:
      steps.append(
        "Stage macOS bundle '\(context.displayName).app' "
          + "(Info.plist, PkgInfo, AppIcon.icns, Contents/MacOS/\(context.productName))"
      )
      if options.strip {
        steps.append("Strip Mach-O binary via strip -x")
      }
      steps.append("Audit otool -L and embed any non-OS dylibs into Contents/Frameworks/")
      if options.sign != .none {
        steps.append("Code-sign bundle inside-out (\(Self.describeSignMode(options.sign)))")
      }
      if options.verify {
        steps.append("Verify otool -L purity and codesign --verify --deep --strict")
      }
      if let profile = options.notarizeProfile {
        steps.append(
          "Notarize '\(context.displayName).app' via Apple notarytool (profile '\(profile)') "
            + "and staple ticket to bundle"
        )
      }
      if options.format == .dmg {
        steps.append("Create compressed UDZO disk image '\(context.artifactPath)' via hdiutil")
        if let profile = options.notarizeProfile {
          steps.append(
            "Notarize '\(context.artifactPath)' via Apple notarytool (profile '\(profile)') "
              + "and staple ticket to DMG"
          )
        }
      }
    case .tarball, .appImage:
      steps.append(
        "Stage Linux AppDir '\(context.displayName).AppDir' "
          + "(AppRun, \(context.bundleIdentifier).desktop, 256x256 PNG icon)"
      )
      if options.strip {
        steps.append("Strip ELF binary via strip --strip-unneeded")
      }
      if options.verify {
        steps.append("Audit dynamic dependencies via ldd")
      }
      if options.format == .tarball {
        steps.append("Archive AppDir into '\(context.artifactPath)' via tar -czf")
      } else {
        steps.append("Build AppImage '\(context.artifactPath)' via appimagetool")
      }
    case .portableWin:
      steps.append(
        "Stage Windows portable directory '\(context.artifactPath)' "
          + "with PerMonitorV2 HiDPI manifest"
      )
      if case .identity(let cert) = options.sign {
        steps.append("Authenticode-sign executable via signtool.exe (\(cert))")
      }
      if options.verify {
        steps.append("Verify staged executable, COFF DLL imports, and sidecar HiDPI manifest")
      }
    }
    return steps
  }

  private static func describeSignMode(_ mode: CodeSignMode) -> String {
    switch mode {
    case .none:
      return "none"
    case .adHoc:
      return "ad-hoc '-'"
    case .identity(let id):
      return "identity '\(id)'"
    }
  }
}
