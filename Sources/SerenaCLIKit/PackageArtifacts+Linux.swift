private import SerenaCore

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

extension PackageArtifacts {
  private struct FlatpakModulePayload: Encodable {
    let name: String
    let buildsystem: String
    let buildCommands: [String]
    let sources: [[String: String]]

    enum CodingKeys: String, CodingKey {
      case name
      case buildsystem
      case buildCommands = "build-commands"
      case sources
    }
  }

  private struct FlatpakManifestPayload: Encodable {
    let id: String
    let runtime: String
    let runtimeVersion: String
    let sdk: String
    let command: String
    let finishArgs: [String]
    let modules: [FlatpakModulePayload]

    enum CodingKeys: String, CodingKey {
      case id
      case runtime
      case runtimeVersion = "runtime-version"
      case sdk
      case command
      case finishArgs = "finish-args"
      case modules
    }
  }

  /// Sanitizes an application or product name into a valid Debian Policy §5.6.1 package name
  /// (`[a-z0-9+.-]`, minimum 2 characters, starting with alphanumeric).
  package static func sanitizeDebianPackageName(_ raw: String) -> String {
    var out = ""
    for byte in raw.utf8 {
      let lower: UInt8 = (byte >= 0x41 && byte <= 0x5A) ? (byte + 32) : byte
      let isAlphaNum =
        (lower >= 0x30 && lower <= 0x39) || (lower >= 0x61 && lower <= 0x7A)
      let isPunct = lower == 0x2B || lower == 0x2D || lower == 0x2E
      if isAlphaNum || (!out.isEmpty && isPunct) {
        out.unicodeScalars.append(Unicode.Scalar(lower))
      } else if !out.isEmpty && !out.hasSuffix("-") {
        out.append("-")
      }
    }
    while out.hasSuffix("-") || out.hasSuffix(".") || out.hasSuffix("+") {
      out.removeLast()
    }
    if out.count < 2 {
      return out.isEmpty ? "serena-app" : "\(out)-app"
    }
    return out
  }

  /// Sanitizes a version string per Debian Policy §5.6.12 (`[A-Za-z0-9.+~:-]` beginning with an
  /// ASCII digit, prefixing `"0~"` when the leading character is non-numeric).
  package static func sanitizeDebianVersion(_ raw: String) -> String {
    let cleaned = Self.stripDesktopControls(raw).trimmingASCIIWhitespace()
    var out = ""
    var previousWasDot = false
    for byte in cleaned.utf8 {
      let isAlphaNum =
        (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
      let isAllowed =
        isAlphaNum || byte == 0x2E || byte == 0x2B || byte == 0x7E || byte == 0x3A || byte == 0x2D
      if isAllowed {
        out.unicodeScalars.append(Unicode.Scalar(byte))
        previousWasDot = (byte == 0x2E)
      } else if !out.isEmpty && !previousWasDot {
        out.append(".")
        previousWasDot = true
      }
    }
    while out.hasPrefix(".") {
      out.removeFirst()
    }
    while out.hasSuffix(".") {
      out.removeLast()
    }
    guard let first = out.utf8.first else {
      return "0.1.0"
    }
    if first < 0x30 || first > 0x39 {
      return "0~\(out)"
    }
    return out
  }

  /// Sanitizes an RPM `Name:` header to `[A-Za-z0-9._+-]` without whitespace or shell metachars.
  package static func sanitizeRPMName(_ raw: String) -> String {
    let cleaned = Self.stripDesktopControls(raw).trimmingASCIIWhitespace()
    var out = ""
    for byte in cleaned.utf8 {
      let isAlphaNum =
        (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
      let isPunct = byte == 0x2E || byte == 0x5F || byte == 0x2B || byte == 0x2D
      if isAlphaNum || (!out.isEmpty && isPunct) {
        out.unicodeScalars.append(Unicode.Scalar(byte))
      } else if !out.isEmpty && !out.hasSuffix("-") {
        out.append("-")
      }
    }
    while out.hasSuffix("-") {
      out.removeLast()
    }
    return out.isEmpty ? "serena-app" : out
  }

  /// Sanitizes a version string for RPM `Version:` headers (disallowing `-` and control chars).
  package static func sanitizeRPMVersion(_ raw: String) -> String {
    var out = ""
    for byte in raw.utf8 {
      let isAlphaNum =
        (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
      if isAlphaNum || byte == 0x2E || byte == 0x7E || byte == 0x5F {
        out.unicodeScalars.append(Unicode.Scalar(byte))
      } else if byte == 0x2D {
        out.append("~")
      } else if byte == 0x2B {
        out.append(".")
      }
    }
    return out.isEmpty ? "0.1.0" : out
  }

  /// Renders a valid freedesktop AppStream 1.0 `.metainfo.xml` component descriptor.
  package static func renderAppStreamMetainfo(
    bundleIdentifier: String,
    displayName: String,
    executableName: String,
    version: String,
    summary: String? = nil,
    license: String? = nil,
    homepage: String? = nil,
    releaseDate: String = "2026-01-01"
  ) -> String {
    let escID = Self.escapeXML(bundleIdentifier)
    let escName = Self.escapeXML(displayName)
    let escSummary = Self.escapeXML(summary ?? "\(displayName) desktop application")
    let escLicense = Self.escapeXML(license ?? "LicenseRef-proprietary")
    let escExec = Self.escapeXML(executableName)
    let escVersion = Self.escapeXML(version)
    let escDate = Self.escapeXML(releaseDate)

    var lines: [String] = [
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
      "<component type=\"desktop-application\">",
      "  <id>\(escID)</id>",
      "  <metadata_license>CC0-1.0</metadata_license>",
      "  <project_license>\(escLicense)</project_license>",
      "  <name>\(escName)</name>",
      "  <summary>\(escSummary)</summary>",
      "  <launchable type=\"desktop-id\">\(escID).desktop</launchable>",
    ]
    if let homepage, !homepage.isEmpty {
      lines.append("  <url type=\"homepage\">\(Self.escapeXML(homepage))</url>")
    }
    lines.append(contentsOf: [
      "  <provides>",
      "    <binary>\(escExec)</binary>",
      "  </provides>",
      "  <releases>",
      "    <release version=\"\(escVersion)\" date=\"\(escDate)\"/>",
      "  </releases>",
      "</component>",
    ])
    return lines.joined(separator: "\n") + "\n"
  }

  /// Renders a Debian RFC 822 `control` metadata file with strict Policy §5.6.12 version and
  /// RFC 822 multiline description sanitization.
  package static func renderDebianControl(
    packageName: String,
    version: String,
    architecture: String,
    installedSizeKiB: Int64,
    maintainer: String = "Serena Packager <packaging@serena.dev>",
    summary: String,
    description: String? = nil,
    homepage: String? = nil,
    section: String = "utils"
  ) -> String {
    let cleanPkg = Self.sanitizeDebianPackageName(packageName)
    let cleanVer = Self.sanitizeDebianVersion(version)
    let cleanArch = Self.sanitizeDebianControlField(architecture, fallback: "amd64")
    let cleanMaint = Self.sanitizeDebianControlField(
      maintainer,
      fallback: "Serena Packager <packaging@serena.dev>"
    )
    let cleanSection = Self.sanitizeDebianControlField(section, fallback: "utils")
    let cleanSummary = Self.sanitizeDebianControlField(summary, fallback: cleanPkg)
    let sizeKiB = max(installedSizeKiB, 1)

    var lines: [String] = [
      "Package: \(cleanPkg)",
      "Version: \(cleanVer)",
      "Section: \(cleanSection)",
      "Priority: optional",
      "Architecture: \(cleanArch)",
      "Installed-Size: \(sizeKiB)",
      "Maintainer: \(cleanMaint)",
    ]
    if let homepage, !homepage.isEmpty {
      let cleanHomepage = Self.sanitizeDebianControlField(homepage, fallback: "")
      if !cleanHomepage.isEmpty {
        lines.append("Homepage: \(cleanHomepage)")
      }
    }
    lines.append("Description: \(cleanSummary)")
    let body = description ?? "\(cleanSummary) packaged with Serena."
    for rawLine in body.split(separator: "\n", omittingEmptySubsequences: false) {
      let cleanLine = Self.stripDesktopControls(String(rawLine))
      lines.append(cleanLine.trimmingASCIIWhitespace().isEmpty ? " ." : " \(cleanLine)")
    }
    return lines.joined(separator: "\n") + "\n"
  }
}

extension PackageArtifacts {
  /// Renders a complete RPM `.spec` file staging binary, `.desktop`, `.metainfo.xml`, full
  /// `hicolor` icon pyramid, resource bundles, and bundled Swift runtime libraries with strict
  /// shell and `%files` quoting.
  package static func renderRPMSpec(
    productName: String,
    displayName: String,
    bundleIdentifier: String,
    version: String,
    release: String = "1",
    summary: String? = nil,
    license: String? = nil,
    homepage: String? = nil,
    hasScalableSVG: Bool = false,
    resourceBundleNames: [String] = [],
    bundledLibraryNames: [String] = []
  ) -> String {
    let safePkgName = Self.sanitizeRPMName(productName)
    let safeVersion = Self.sanitizeRPMVersion(version)
    let safeRelease = Self.sanitizeRPMVersion(release)
    let safeSummary = Self.escapeRPMText(summary ?? "\(displayName) desktop application")
    let safeLicense = Self.sanitizeRPMHeaderValue(license ?? "Proprietary")

    var lines: [String] = [
      "Name:           \(safePkgName)",
      "Version:        \(safeVersion)",
      "Release:        \(safeRelease)%{?dist}",
      "Summary:        \(safeSummary)",
      "License:        \(safeLicense)",
    ]
    if let homepage, !homepage.isEmpty {
      lines.append("URL:            \(Self.sanitizeRPMHeaderValue(homepage))")
    }
    lines.append(contentsOf: [
      "",
      "%description",
      "\(Self.escapeRPMText(displayName)) packaged with Serena.",
    ])
    lines.append(
      contentsOf: Self.renderRPMInstallLines(
        productName: productName,
        bundleIdentifier: bundleIdentifier,
        hasScalableSVG: hasScalableSVG,
        resourceBundleNames: resourceBundleNames,
        bundledLibraryNames: bundledLibraryNames
      )
    )
    lines.append(
      contentsOf: Self.renderRPMFilesLines(
        productName: productName,
        bundleIdentifier: bundleIdentifier,
        hasScalableSVG: hasScalableSVG,
        hasLibEntries: !resourceBundleNames.isEmpty || !bundledLibraryNames.isEmpty
      )
    )
    return lines.joined(separator: "\n") + "\n"
  }

  private static func renderRPMInstallLines(
    productName: String,
    bundleIdentifier: String,
    hasScalableSVG: Bool,
    resourceBundleNames: [String],
    bundledLibraryNames: [String]
  ) -> [String] {
    let qProd = Self.quoteRPMShellSegment(productName)
    let qDesktop = Self.quoteRPMShellSegment("\(bundleIdentifier).desktop")
    let qMeta = Self.quoteRPMShellSegment("\(bundleIdentifier).metainfo.xml")
    let qPng = Self.quoteRPMShellSegment("\(bundleIdentifier).png")
    let qSvg = Self.quoteRPMShellSegment("\(bundleIdentifier).svg")

    var lines: [String] = [
      "",
      "%install",
      "rm -rf %{buildroot}",
      "mkdir -p %{buildroot}%{_bindir}",
      "mkdir -p %{buildroot}%{_datadir}/applications",
      "mkdir -p %{buildroot}%{_datadir}/metainfo",
      "install -m 0755 %{_sourcedir}/usr/bin/\(qProd) %{buildroot}%{_bindir}/\(qProd)",
      "install -m 0644 %{_sourcedir}/usr/share/applications/\(qDesktop) "
        + "%{buildroot}%{_datadir}/applications/\(qDesktop)",
      "install -m 0644 %{_sourcedir}/usr/share/metainfo/\(qMeta) "
        + "%{buildroot}%{_datadir}/metainfo/\(qMeta)",
    ]
    for size in PackageIconSynthesizer.freeDesktopIconSizes {
      let iconDir = "%{_datadir}/icons/hicolor/\(size)x\(size)/apps"
      lines.append("mkdir -p %{buildroot}\(iconDir)")
      lines.append(
        "install -m 0644 %{_sourcedir}/usr/share/icons/hicolor/\(size)x\(size)/apps/\(qPng) "
          + "%{buildroot}\(iconDir)/\(qPng)"
      )
    }
    if hasScalableSVG {
      let svgDir = "%{_datadir}/icons/hicolor/scalable/apps"
      lines.append("mkdir -p %{buildroot}\(svgDir)")
      lines.append(
        "install -m 0644 %{_sourcedir}/usr/share/icons/hicolor/scalable/apps/\(qSvg) "
          + "%{buildroot}\(svgDir)/\(qSvg)"
      )
    }
    if !resourceBundleNames.isEmpty || !bundledLibraryNames.isEmpty {
      lines.append("mkdir -p %{buildroot}%{_libdir}/\(qProd)")
      for bundle in resourceBundleNames {
        let qBundle = Self.quoteRPMShellSegment(bundle)
        lines.append(
          "cp -a %{_sourcedir}/usr/lib/\(qProd)/\(qBundle) "
            + "%{buildroot}%{_libdir}/\(qProd)/\(qBundle)"
        )
      }
      for lib in bundledLibraryNames {
        let qLib = Self.quoteRPMShellSegment(lib)
        lines.append(
          "install -m 0755 %{_sourcedir}/usr/lib/\(qProd)/\(qLib) "
            + "%{buildroot}%{_libdir}/\(qProd)/\(qLib)"
        )
      }
    }
    return lines
  }

  private static func renderRPMFilesLines(
    productName: String,
    bundleIdentifier: String,
    hasScalableSVG: Bool,
    hasLibEntries: Bool
  ) -> [String] {
    let fProd = Self.escapeRPMFilesSegment(productName)
    let fID = Self.escapeRPMFilesSegment(bundleIdentifier)
    var lines: [String] = [
      "",
      "%files",
      "\"%{_bindir}/\(fProd)\"",
      "\"%{_datadir}/applications/\(fID).desktop\"",
      "\"%{_datadir}/metainfo/\(fID).metainfo.xml\"",
    ]
    for size in PackageIconSynthesizer.freeDesktopIconSizes {
      lines.append("\"%{_datadir}/icons/hicolor/\(size)x\(size)/apps/\(fID).png\"")
    }
    if hasScalableSVG {
      lines.append("\"%{_datadir}/icons/hicolor/scalable/apps/\(fID).svg\"")
    }
    if hasLibEntries {
      lines.append("\"%{_libdir}/\(fProd)\"")
    }
    return lines
  }

  /// Renders a deterministic Flatpak JSON manifest declaring Wayland/X11/DRI GPU/D-Bus
  /// permissions and POSIX-quoted install commands for binary, desktop entry, metainfo, icons,
  /// resource bundles, and bundled runtime libraries.
  package static func renderFlatpakManifest(
    bundleIdentifier: String,
    productName: String,
    runtime: String = "org.freedesktop.Platform",
    runtimeVersion: String = "24.08",
    sdk: String = "org.freedesktop.Sdk",
    hasScalableSVG: Bool = false,
    resourceBundleNames: [String] = [],
    bundledLibraryNames: [String] = []
  ) -> String {
    let safeID = Self.stripDesktopControls(bundleIdentifier)
    let safeProduct = Self.stripDesktopControls(productName)
    let qProd = "'\(Self.escapePOSIXSingleQuoted(safeProduct))'"
    let qDesk = "'\(Self.escapePOSIXSingleQuoted("\(safeID).desktop"))'"
    let qMeta = "'\(Self.escapePOSIXSingleQuoted("\(safeID).metainfo.xml"))'"
    let qPng = "'\(Self.escapePOSIXSingleQuoted("\(safeID).png"))'"
    let qSvg = "'\(Self.escapePOSIXSingleQuoted("\(safeID).svg"))'"

    var commands: [String] = [
      "install -Dm755 bin/\(qProd) /app/bin/\(qProd)",
      "install -Dm644 share/applications/\(qDesk) /app/share/applications/\(qDesk)",
      "install -Dm644 share/metainfo/\(qMeta) /app/share/metainfo/\(qMeta)",
    ]
    for size in PackageIconSynthesizer.freeDesktopIconSizes {
      let dir = "icons/hicolor/\(size)x\(size)/apps"
      commands.append("install -Dm644 share/\(dir)/\(qPng) /app/share/\(dir)/\(qPng)")
    }
    if hasScalableSVG {
      let dir = "icons/hicolor/scalable/apps"
      commands.append("install -Dm644 share/\(dir)/\(qSvg) /app/share/\(dir)/\(qSvg)")
    }
    if !resourceBundleNames.isEmpty || !bundledLibraryNames.isEmpty {
      commands.append("install -d /app/lib/\(qProd)")
      for bundle in resourceBundleNames {
        let qBundle = "'\(Self.escapePOSIXSingleQuoted(Self.stripDesktopControls(bundle)))'"
        commands.append("cp -a lib/\(qProd)/\(qBundle) /app/lib/\(qProd)/\(qBundle)")
      }
      for lib in bundledLibraryNames {
        let qLib = "'\(Self.escapePOSIXSingleQuoted(Self.stripDesktopControls(lib)))'"
        commands.append("install -Dm755 lib/\(qProd)/\(qLib) /app/lib/\(qProd)/\(qLib)")
      }
    }

    let payload = FlatpakManifestPayload(
      id: safeID,
      runtime: Self.stripDesktopControls(runtime),
      runtimeVersion: Self.stripDesktopControls(runtimeVersion),
      sdk: Self.stripDesktopControls(sdk),
      command: safeProduct,
      finishArgs: [
        "--share=ipc",
        "--socket=fallback-x11",
        "--socket=wayland",
        "--device=dri",
        "--talk-name=org.freedesktop.portal.Desktop",
      ],
      modules: [
        FlatpakModulePayload(
          name: safeProduct,
          buildsystem: "simple",
          buildCommands: commands,
          sources: [["type": "dir", "path": "."]]
        )
      ]
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(payload) else {
      return "{}\n"
    }
    return String(decoding: data, as: UTF8.self) + "\n"
  }

  private static func sanitizeDebianControlField(_ raw: String, fallback: String) -> String {
    let cleaned = Self.stripDesktopControls(raw).trimmingASCIIWhitespace()
    return cleaned.isEmpty ? fallback : cleaned
  }

  private static func sanitizeRPMHeaderValue(_ raw: String) -> String {
    Self.escapeRPMText(Self.stripDesktopControls(raw).trimmingASCIIWhitespace())
  }

  private static func escapeRPMText(_ raw: String) -> String {
    let cleaned = Self.stripDesktopControls(raw)
    var out = ""
    out.reserveCapacity(cleaned.utf8.count)
    for scalar in cleaned.unicodeScalars {
      if scalar == "%" {
        out += "%%"
      } else {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  private static func quoteRPMShellSegment(_ raw: String) -> String {
    "'\(Self.escapePOSIXSingleQuoted(Self.escapeRPMText(raw)))'"
  }

  private static func escapeRPMFilesSegment(_ raw: String) -> String {
    let pctEscaped = Self.escapeRPMText(raw)
    var out = ""
    out.reserveCapacity(pctEscaped.utf8.count)
    for scalar in pctEscaped.unicodeScalars {
      if scalar == "\\" {
        out += "\\\\"
      } else if scalar == "\"" {
        out += "\\\""
      } else {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }
}
