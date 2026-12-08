#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Deterministic generators for macOS, Linux, and Windows application packaging files.
public enum PackageArtifacts {
  private struct InfoPlistPayload: Encodable {
    let developmentRegion = "en"
    let displayName: String
    let executable: String
    let iconFile: String
    let identifier: String
    let infoDictionaryVersion = "6.0"
    let name: String
    let packageType = "APPL"
    let shortVersionString: String
    let version: String
    let minimumSystemVersion: String
    let highResolutionCapable = true
    let supportsAutomaticGraphicsSwitching = true

    enum CodingKeys: String, CodingKey {
      case developmentRegion = "CFBundleDevelopmentRegion"
      case displayName = "CFBundleDisplayName"
      case executable = "CFBundleExecutable"
      case iconFile = "CFBundleIconFile"
      case identifier = "CFBundleIdentifier"
      case infoDictionaryVersion = "CFBundleInfoDictionaryVersion"
      case name = "CFBundleName"
      case packageType = "CFBundlePackageType"
      case shortVersionString = "CFBundleShortVersionString"
      case version = "CFBundleVersion"
      case minimumSystemVersion = "LSMinimumSystemVersion"
      case highResolutionCapable = "NSHighResolutionCapable"
      case supportsAutomaticGraphicsSwitching = "NSSupportsAutomaticGraphicsSwitching"
    }
  }

  /// Eight-byte macOS `Contents/PkgInfo` payload (`"APPL????"`).
  public static let pkgInfoBytes: [UInt8] = Array("APPL????".utf8)

  /// Escapes XML 1.0 special characters (`&`, `<`, `>`, `"`, `'`) and strips illegal controls.
  public static func escapeXML(_ text: String) -> String {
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

  /// Renders a standards-compliant macOS `Contents/Info.plist` via `PropertyListEncoder`.
  public static func renderInfoPlist(
    executable: String,
    bundleIdentifier: String,
    displayName: String,
    version: String,
    buildNumber: String,
    iconFileName: String = "AppIcon",
    minimumSystemVersion: String = "27.0"
  ) -> String {
    let cleanDisplay = Self.stripIllegalXMLScalars(displayName)
    let payload = InfoPlistPayload(
      displayName: cleanDisplay,
      executable: Self.stripIllegalXMLScalars(executable),
      iconFile: Self.stripIllegalXMLScalars(iconFileName),
      identifier: Self.stripIllegalXMLScalars(bundleIdentifier),
      name: cleanDisplay,
      shortVersionString: Self.stripIllegalXMLScalars(version),
      version: Self.stripIllegalXMLScalars(buildNumber),
      minimumSystemVersion: Self.stripIllegalXMLScalars(minimumSystemVersion)
    )
    return Self.encodeXMLPropertyList(payload)
  }

  /// Renders default hardened-runtime macOS entitlements plist via `PropertyListEncoder`.
  public static func renderDefaultEntitlements(allowNetworkClient: Bool = false) -> String {
    let entitlements: [String: Bool] =
      allowNetworkClient ? ["com.apple.security.network.client": true] : [:]
    return Self.encodeXMLPropertyList(entitlements)
  }

  /// Renders a FreeDesktop `.desktop` entry, stripping newlines and control characters safely.
  public static func renderDesktopEntry(
    displayName: String,
    executableName: String,
    iconName: String,
    bundleIdentifier: String,
    categories: [String] = ["Utility"]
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

    return """
      [Desktop Entry]
      Type=Application
      Name=\(safeName)
      Exec=\(safeExec)
      Icon=\(safeIcon)
      Categories=\(categoriesLine)
      StartupWMClass=\(safeWMClass)
      Terminal=false
      """
  }

  /// Renders a POSIX `/bin/sh` AppDir `AppRun` launcher with safe single-quote escaping.
  public static func renderAppRun(executableName: String) -> String {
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
  public static func renderWindowsManifest(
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
  private static func encodeXMLPropertyList<T: Encodable>(_ value: T) -> String {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .xml
    guard let data = try? encoder.encode(value) else {
      return ""
    }
    return String(decoding: data, as: UTF8.self)
  }

  private static func stripIllegalXMLScalars(_ text: String) -> String {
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

  /// Removes newlines and ASCII control characters from FreeDesktop values.
  private static func stripDesktopControls(_ text: String) -> String {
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

  /// Removes control characters and escapes backslashes for FreeDesktop string values.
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

  /// Escapes `%` field codes and applies two-pass FreeDesktop `Exec=` quoting when reserved
  /// characters are present.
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

  /// Escapes single quotes for safe embedding inside a POSIX `'...'` shell literal.
  private static func escapePOSIXSingleQuoted(_ text: String) -> String {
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

  /// Normalizes a semantic version into a 4-part Windows `major.minor.build.revision` value,
  /// clamping segments above `65535` to `65535`.
  private static func normalizeWindowsAssemblyVersion(_ version: String) -> String {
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
    return "\(numbers[0]).\(numbers[1]).\(numbers[2]).\(numbers[3])"
  }
}
