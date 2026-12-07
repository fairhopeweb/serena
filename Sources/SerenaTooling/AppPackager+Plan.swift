extension AppPackager {
  internal static func buildDryRunPlan(for context: ResolvedPackageContext) -> [String] {
    let options = context.options
    var plan: [String] = []

    if let prebuilt = options.prebuiltBinaryPath {
      plan.append("Use prebuilt executable at '\(prebuilt)'")
    } else if options.universal {
      plan.append(
        "Build universal macOS release binary '\(context.productName)' "
          + "(arm64-apple-macosx + x86_64-apple-macosx) and combine with lipo"
      )
    } else {
      var flags: [String] = []
      if options.staticSwiftStdlib {
        flags.append("--static-swift-stdlib")
      }
      if options.guiSubsystem {
        flags.append("/SUBSYSTEM:WINDOWS")
      }
      let suffix = flags.isEmpty ? "" : " (\(flags.joined(separator: ", ")))"
      plan.append(
        "Build release product '\(context.productName)' from '\(options.packagePath)'\(suffix)"
      )
    }

    plan.append(contentsOf: Self.formatSpecificDryRunSteps(for: context))
    return plan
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
      if options.format == .dmg {
        steps.append("Create compressed UDZO disk image '\(context.artifactPath)' via hdiutil")
      }
      if let profile = options.notarizeProfile {
        steps.append("Submit to Apple notarytool (profile '\(profile)') and staple ticket")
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
        steps.append("Verify staged executable and sidecar HiDPI manifest")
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
