/// Deterministic generators for macOS, Linux, and Windows application packaging files.
package enum PackageArtifacts {
  /// Eight-byte macOS `Contents/PkgInfo` payload (`"APPL????"`).
  package static let pkgInfoBytes: [UInt8] = Array("APPL????".utf8)

  /// Escapes XML 1.0 special characters (`&`, `<`, `>`, `"`, `'`) and strips illegal controls.
  package static func escapeXML(_ text: String) -> String {
    var out = ""
    out.reserveCapacity(text.utf8.count)
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x26:
        out += "&amp;"
      case 0x3C:
        out += "&lt;"
      case 0x3E:
        out += "&gt;"
      case 0x22:
        out += "&quot;"
      case 0x27:
        out += "&apos;"
      case 0x09, 0x0A, 0x0D:
        out.unicodeScalars.append(scalar)
      case 0x00..<0x20, 0x7F, 0xFFFE, 0xFFFF:
        continue
      default:
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  /// Renders a standards-compliant macOS `Contents/Info.plist` covering core bundle metadata,
  /// URL schemes, document types, `LSUIElement`, category, privacy descriptions, Sparkle keys,
  /// and copyright.
  package static func renderInfoPlist(
    executable: String,
    bundleIdentifier: String,
    displayName: String,
    version: String,
    buildNumber: String,
    iconFileName: String = "AppIcon",
    minimumSystemVersion: String = "27.0",
    manifest: SerenaAppManifest? = nil,
    sparkleFeedURL: String? = nil
  ) -> String {
    let cleanDisplay = Self.stripIllegalXMLScalars(displayName)
    let cleanBundleID = Self.stripIllegalXMLScalars(bundleIdentifier)
    var dict: [String: PlistValue] = [
      "CFBundleDevelopmentRegion": .string("en"),
      "CFBundleDisplayName": .string(cleanDisplay),
      "CFBundleExecutable": .string(Self.stripIllegalXMLScalars(executable)),
      "CFBundleIconFile": .string(Self.stripIllegalXMLScalars(iconFileName)),
      "CFBundleIdentifier": .string(cleanBundleID),
      "CFBundleInfoDictionaryVersion": .string("6.0"),
      "CFBundleName": .string(cleanDisplay),
      "CFBundlePackageType": .string("APPL"),
      "CFBundleShortVersionString": .string(Self.stripIllegalXMLScalars(version)),
      "CFBundleVersion": .string(Self.stripIllegalXMLScalars(buildNumber)),
      "LSMinimumSystemVersion": .string(Self.stripIllegalXMLScalars(minimumSystemVersion)),
      "NSHighResolutionCapable": .bool(true),
      "NSSupportsAutomaticGraphicsSwitching": .bool(true),
    ]
    Self.populateExtendedInfoPlistKeys(
      into: &dict,
      bundleIdentifier: cleanBundleID,
      manifest: manifest,
      sparkleFeedURL: sparkleFeedURL
    )
    return Self.renderXMLPlistDocument(.dict(dict))
  }

  private static func populateExtendedInfoPlistKeys(
    into dict: inout [String: PlistValue],
    bundleIdentifier: String,
    manifest: SerenaAppManifest?,
    sparkleFeedURL: String?
  ) {
    if let urlSchemes = manifest?.urlSchemes, !urlSchemes.isEmpty {
      dict["CFBundleURLTypes"] = .array(
        urlSchemes.map { entry in
          var entryDict: [String: PlistValue] = [
            "CFBundleURLName": .string(
              Self.stripIllegalXMLScalars(entry.name ?? bundleIdentifier)
            ),
            "CFBundleURLSchemes": .array(
              entry.schemes.map { .string(Self.stripIllegalXMLScalars($0)) }
            ),
          ]
          if let role = entry.role {
            entryDict["CFBundleTypeRole"] = .string(Self.stripIllegalXMLScalars(role))
          }
          return .dict(entryDict)
        }
      )
    }
    if let documentTypes = manifest?.documentTypes, !documentTypes.isEmpty {
      dict["CFBundleDocumentTypes"] = .array(documentTypes.map(Self.renderDocumentTypeDict))
    }
    if manifest?.lsUIElement == true {
      dict["LSUIElement"] = .bool(true)
    }
    if let category = manifest?.category {
      dict["LSApplicationCategoryType"] = .string(Self.stripIllegalXMLScalars(category))
    }
    if let privacy = manifest?.privacyDescriptions {
      for (key, value) in privacy {
        let cleanKey = Self.stripIllegalXMLScalars(key)
        if !cleanKey.isEmpty {
          dict[cleanKey] = .string(Self.stripIllegalXMLScalars(value))
        }
      }
    }
    for (key, value) in manifest?.infoPlistEntries ?? [:]
    where !mandatoryInfoPlistKeys.contains(key) {
      dict[key] = PlistValue(manifestValue: value)
    }
    if let enabled = manifest?.sparkle?.enableAutomaticChecks {
      dict["SUEnableAutomaticChecks"] = .bool(enabled)
    }
    if let enabled = manifest?.sparkle?.automaticallyUpdate {
      dict["SUAutomaticallyUpdate"] = .bool(enabled)
    }
    if let effectiveFeed = sparkleFeedURL ?? manifest?.sparkle?.feedURL {
      dict["SUFeedURL"] = .string(Self.stripIllegalXMLScalars(effectiveFeed))
    }
    if let publicEDKey = manifest?.sparkle?.publicEDKey {
      dict["SUPublicEDKey"] = .string(Self.stripIllegalXMLScalars(publicEDKey))
    }
    if let copyright = manifest?.copyright {
      dict["NSHumanReadableCopyright"] = .string(Self.stripIllegalXMLScalars(copyright))
    }
  }

  private static func renderDocumentTypeDict(_ doc: DocumentTypeEntry) -> PlistValue {
    var docDict: [String: PlistValue] = [
      "CFBundleTypeName": .string(Self.stripIllegalXMLScalars(doc.name)),
      "CFBundleTypeRole": .string(Self.stripIllegalXMLScalars(doc.role ?? "Viewer")),
    ]
    if let extensions = doc.extensions, !extensions.isEmpty {
      docDict["CFBundleTypeExtensions"] = .array(
        extensions.map { .string(Self.stripIllegalXMLScalars($0)) }
      )
    }
    if let contentTypes = doc.contentTypes, !contentTypes.isEmpty {
      docDict["LSItemContentTypes"] = .array(
        contentTypes.map { .string(Self.stripIllegalXMLScalars($0)) }
      )
    }
    if let mimeTypes = doc.mimeTypes, !mimeTypes.isEmpty {
      docDict["CFBundleTypeMIMETypes"] = .array(
        mimeTypes.map { .string(Self.stripIllegalXMLScalars($0)) }
      )
    }
    if let iconFile = doc.iconFile {
      docDict["CFBundleTypeIconFile"] = .string(Self.stripIllegalXMLScalars(iconFile))
    }
    return .dict(docDict)
  }

  /// Renders default hardened-runtime macOS entitlements plist.
  package static func renderDefaultEntitlements(allowNetworkClient: Bool = false) -> String {
    let entitlements: [String: PlistValue] =
      allowNetworkClient ? ["com.apple.security.network.client": .bool(true)] : [:]
    return Self.renderXMLPlistDocument(.dict(entitlements))
  }

  /// Renders a FreeDesktop `.desktop` entry, stripping newlines and control characters safely.
  package static func renderDesktopEntry(
    displayName: String,
    executableName: String,
    iconName: String,
    bundleIdentifier: String,
    categories: [String] = ["Utility"],
    mimeTypes: [String] = []
  ) -> String {
    let safeName = Self.sanitizeDesktopValue(displayName)
    let safeExec = Self.formatDesktopExec(Self.stripDesktopControls(executableName))
    let safeIcon = Self.sanitizeDesktopValue(iconName)
    let safeWMClass = Self.sanitizeDesktopValue(bundleIdentifier)
    let cleanedCategories = categories.compactMap { raw -> String? in
      let cleaned = String(Self.sanitizeDesktopValue(raw).filter { $0 != ";" })
      return cleaned.isEmpty ? nil : cleaned
    }
    let categoryList = cleanedCategories.isEmpty ? ["Utility"] : cleanedCategories
    let categoriesLine = categoryList.joined(separator: ";") + ";"

    var lines: [String] = [
      "[Desktop Entry]",
      "Type=Application",
      "Name=\(safeName)",
      "Exec=\(safeExec)",
      "Icon=\(safeIcon)",
      "Categories=\(categoriesLine)",
      "StartupWMClass=\(safeWMClass)",
      "Terminal=false",
    ]
    let cleanedMimes = Self.sanitizeDesktopSemicolonList(mimeTypes)
    if !cleanedMimes.isEmpty {
      lines.append("MimeType=\(cleanedMimes.joined(separator: ";"));")
    }
    return lines.joined(separator: "\n")
  }

  /// Renders a POSIX `/bin/sh` AppDir `AppRun` launcher with safe single-quote escaping.
  package static func renderAppRun(executableName: String) -> String {
    let cleaned = Self.stripDesktopControls(executableName)
    let escaped = Self.escapePOSIXSingleQuoted(cleaned)
    return """
      #!/bin/sh
      set -eu
      HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
      export LD_LIBRARY_PATH="$HERE/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      exec "$HERE/usr/bin/"'\(escaped)' "$@"
      """
  }

  /// Renders a Windows application manifest declaring `PerMonitorV2` HiDPI, UTF-8, and long paths.
  package static func renderWindowsManifest(
    displayName: String,
    version: String,
    bundleIdentifier: String
  ) -> String {
    let winVersion = Self.normalizeWindowsAssemblyVersion(version)
    let escName = Self.escapeXML(bundleIdentifier)
    let escDescription = Self.escapeXML(displayName)

    return """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
        <assemblyIdentity
          version="\(winVersion)"
          processorArchitecture="*"
          name="\(escName)"
          type="win32"/>
        <description>\(escDescription)</description>
        <application xmlns="urn:schemas-microsoft-com:asm.v3">
          <windowsSettings>
            <dpiAware \
      xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true/pm</dpiAware>
            <dpiAwareness \
      xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>
            <longPathAware \
      xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">true</longPathAware>
            <activeCodePage \
      xmlns="http://schemas.microsoft.com/SMI/2019/WindowsSettings">UTF-8</activeCodePage>
          </windowsSettings>
        </application>
      </assembly>
      """
  }
}

extension PackageArtifacts {
  internal static func stripIllegalXMLScalars(_ text: String) -> String {
    var scalars = String.UnicodeScalarView()
    scalars.reserveCapacity(text.unicodeScalars.count)
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x09, 0x0A, 0x0D:
        scalars.append(scalar)
      case 0x00..<0x20, 0x7F, 0xFFFE, 0xFFFF:
        continue
      default:
        scalars.append(scalar)
      }
    }
    return String(scalars)
  }

  /// Removes newlines and ASCII control characters from single-line values.
  internal static func stripDesktopControls(_ text: String) -> String {
    var scalars = String.UnicodeScalarView()
    scalars.reserveCapacity(text.unicodeScalars.count)
    for scalar in text.unicodeScalars {
      if scalar.value < 0x20 || scalar.value == 0x7F {
        continue
      }
      scalars.append(scalar)
    }
    return String(scalars)
  }

  private static func sanitizeDesktopValue(_ text: String) -> String {
    let stripped = Self.stripDesktopControls(text)
    var out = ""
    out.reserveCapacity(stripped.utf8.count)
    for scalar in stripped.unicodeScalars {
      if scalar == "\\" {
        out += "\\\\"
      } else {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  private static func sanitizeDesktopSemicolonList(_ items: [String]) -> [String] {
    var result: [String] = []
    var seen: Set<String> = []
    for raw in items {
      let cleaned = String(Self.sanitizeDesktopValue(raw).filter { $0 != ";" })
      if !cleaned.isEmpty && seen.insert(cleaned).inserted {
        result.append(cleaned)
      }
    }
    return result
  }

  private static func formatDesktopExec(_ executableName: String) -> String {
    let percentEscaped = Self.escapeDesktopPercent(executableName)
    let reserved = Set<UInt8>(Array(" \t\"'\\><~|&;$*?#()`=".utf8))
    let needsQuoting = percentEscaped.utf8.contains { reserved.contains($0) }
    guard needsQuoting else {
      return percentEscaped
    }
    var out = "\""
    for scalar in percentEscaped.unicodeScalars {
      switch scalar.value {
      case 0x5C:
        out += "\\\\\\\\"
      case 0x22:
        out += "\\\\\""
      case 0x24:
        out += "\\\\$"
      case 0x60:
        out += "\\\\`"
      default:
        out.unicodeScalars.append(scalar)
      }
    }
    out += "\""
    return out
  }

  private static func escapeDesktopPercent(_ text: String) -> String {
    var out = ""
    out.reserveCapacity(text.utf8.count)
    for scalar in text.unicodeScalars {
      if scalar == "%" {
        out += "%%"
      } else {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  internal static func escapePOSIXSingleQuoted(_ text: String) -> String {
    var out = ""
    out.reserveCapacity(text.utf8.count)
    for scalar in text.unicodeScalars {
      if scalar == "'" {
        out += "'\\''"
      } else {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  /// Normalizes a semantic version into a 4-part Windows `major.minor.build.revision` tuple,
  /// clamping segments above `65535` to `65535`.
  internal static func normalizeWindowsVersionComponents(_ version: String) -> [UInt16] {
    let core = String(version.prefix { $0 != "-" && $0 != "+" })
    let rawParts = core.split(separator: ".", omittingEmptySubsequences: false)
    var numbers: [UInt16] = []
    numbers.reserveCapacity(4)
    for rawPart in rawParts.prefix(4) {
      let digits = String(rawPart.prefix { $0 >= "0" && $0 <= "9" })
      if digits.isEmpty {
        numbers.append(0)
      } else if let value = UInt64(digits) {
        numbers.append(UInt16(min(value, 65_535)))
      } else {
        numbers.append(65_535)
      }
    }
    while numbers.count < 4 {
      numbers.append(0)
    }
    return numbers
  }

  /// Normalizes a semantic version into a 4-part Windows `major.minor.build.revision` string.
  internal static func normalizeWindowsAssemblyVersion(_ version: String) -> String {
    let parts = Self.normalizeWindowsVersionComponents(version)
    return "\(parts[0]).\(parts[1]).\(parts[2]).\(parts[3])"
  }
}
