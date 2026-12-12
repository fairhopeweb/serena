private import SerenaCore

extension PackageArtifacts {
  /// Renders a Windows PE resource script (`.rc`) defining `IDI_APP_ICON`, `VS_VERSION_INFO`,
  /// and `1 RT_MANIFEST` with strict RC string escaping.
  package static func renderWindowsResourceScript(
    productName: String,
    displayName: String,
    executableFileName: String,
    iconFileName: String,
    version: String,
    companyName: String? = nil,
    copyright: String? = nil,
    description: String? = nil
  ) -> String {
    let parts = Self.normalizeWindowsVersionComponents(version)
    let commaVer = "\(parts[0]),\(parts[1]),\(parts[2]),\(parts[3])"
    let dotVer = "\(parts[0]).\(parts[1]).\(parts[2]).\(parts[3])"
    let rcIcon = Self.escapeRCString(iconFileName)
    let rcManifest = Self.escapeRCString("\(executableFileName).manifest")
    let rcCompany = Self.escapeRCString(Self.stripCNPrefix(companyName ?? displayName))
    let rcDesc = Self.escapeRCString(description ?? "\(displayName) Application")
    let rcProduct = Self.escapeRCString(displayName)
    let rcInternal = Self.escapeRCString(productName)
    let rcOrig = Self.escapeRCString(executableFileName)
    let rcCopyright = Self.escapeRCString(copyright ?? "Copyright \(displayName)")

    return """
      #define IDI_APP_ICON 101
      #define VS_VERSION_INFO 1
      #define RT_MANIFEST 24

      IDI_APP_ICON ICON "\(rcIcon)"
      1 RT_MANIFEST "\(rcManifest)"

      VS_VERSION_INFO VERSIONINFO
        FILEVERSION \(commaVer)
        PRODUCTVERSION \(commaVer)
        FILEFLAGSMASK 0x3fL
        FILEFLAGS 0x0L
        FILEOS 0x40004L
        FILETYPE 0x1L
        FILESUBTYPE 0x0L
      BEGIN
        BLOCK "StringFileInfo"
        BEGIN
          BLOCK "040904B0"
          BEGIN
            VALUE "CompanyName", "\(rcCompany)"
            VALUE "FileDescription", "\(rcDesc)"
            VALUE "FileVersion", "\(dotVer)"
            VALUE "InternalName", "\(rcInternal)"
            VALUE "LegalCopyright", "\(rcCopyright)"
            VALUE "OriginalFilename", "\(rcOrig)"
            VALUE "ProductName", "\(rcProduct)"
            VALUE "ProductVersion", "\(dotVer)"
          END
        END
        BLOCK "VarFileInfo"
        BEGIN
          VALUE "Translation", 0x0409, 1200
        END
      END
      """ + "\n"
  }

  /// Renders a valid Windows MSIX `AppxManifest.xml` declaring `Identity`, `Properties`,
  /// `Applications`, `uap:VisualElements`, and `rescap:Capability Name="runFullTrust"`.
  package static func renderMSIXManifest(
    bundleIdentifier: String,
    displayName: String,
    executableFileName: String,
    version: String,
    publisher: String? = nil,
    architecture: String = "x64",
    description: String? = nil
  ) -> String {
    let winVersion = Self.normalizeWindowsAssemblyVersion(version)
    let cleanDisplay = Self.stripDesktopControls(displayName).trimmingASCIIWhitespace()
    let cleanPublisher = Self.stripDesktopControls(publisher ?? "").trimmingASCIIWhitespace()
    let effectivePub = cleanPublisher.isEmpty ? "CN=\(cleanDisplay)" : cleanPublisher
    let x500Publisher =
      effectivePub.uppercased().hasPrefix("CN=") ? effectivePub : "CN=\(effectivePub)"
    let publisherDisplay = Self.stripCNPrefix(x500Publisher)
    let msixArch = Self.normalizeMSIXArchitecture(architecture)
    let msixIdentityName = Self.normalizeMSIXIdentityName(bundleIdentifier)

    let escID = Self.escapeXML(msixIdentityName)
    let escPublisher = Self.escapeXML(x500Publisher)
    let escDisplay = Self.escapeXML(displayName)
    let escPubDisplay = Self.escapeXML(publisherDisplay)
    let escExe = Self.escapeXML(executableFileName)
    let escDesc = Self.escapeXML(description ?? "\(displayName) desktop application")
    let rescapNS =
      "http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities"

    return """
      <?xml version="1.0" encoding="utf-8"?>
      <Package
        xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"
        xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10"
        xmlns:rescap="\(rescapNS)"
        IgnorableNamespaces="uap rescap">
        <Identity
          Name="\(escID)"
          Publisher="\(escPublisher)"
          Version="\(winVersion)"
          ProcessorArchitecture="\(msixArch)"/>
        <Properties>
          <DisplayName>\(escDisplay)</DisplayName>
          <PublisherDisplayName>\(escPubDisplay)</PublisherDisplayName>
          <Logo>Assets\\StoreLogo.png</Logo>
        </Properties>
        <Dependencies>
          <TargetDeviceFamily
            Name="Windows.Desktop"
            MinVersion="10.0.19041.0"
            MaxVersionTested="10.0.26100.0"/>
        </Dependencies>
        <Resources>
          <Resource Language="en-us"/>
        </Resources>
        <Applications>
          <Application
            Id="App"
            Executable="\(escExe)"
            EntryPoint="Windows.FullTrustApplication">
            <uap:VisualElements
              DisplayName="\(escDisplay)"
              Description="\(escDesc)"
              BackgroundColor="transparent"
              Square150x150Logo="Assets\\Square150x150Logo.png"
              Square44x44Logo="Assets\\Square44x44Logo.png"/>
          </Application>
        </Applications>
        <Capabilities>
          <rescap:Capability Name="runFullTrust"/>
        </Capabilities>
      </Package>
      """ + "\n"
  }

  /// Renders a Windows Inno Setup (`.iss`) installer script separating unquoted `[Setup]`
  /// directive values from double-quoted `[Files]`/`[Icons]`/`[Run]` parameters and installing
  /// any staged SwiftPM resource bundles.
  package static func renderInnoSetupScript(
    productName: String,
    displayName: String,
    executableFileName: String,
    bundleIdentifier: String,
    version: String,
    publisher: String? = nil,
    iconFileName: String,
    architecture: String = "x64",
    resourceBundleNames: [String] = []
  ) -> String {
    let setupAppID = Self.escapeInnoSetupDirectiveValue(bundleIdentifier)
    let setupName = Self.escapeInnoSetupDirectiveValue(displayName)
    let setupVer = Self.escapeInnoSetupDirectiveValue(version)
    let setupPub = Self.escapeInnoSetupDirectiveValue(Self.stripCNPrefix(publisher ?? displayName))
    let setupExe = Self.escapeInnoSetupDirectiveValue(executableFileName)
    let setupIcon = Self.escapeInnoSetupDirectiveValue(iconFileName)
    let setupOut = Self.escapeInnoSetupDirectiveValue("\(productName)-\(version)-setup")
    let archMode = architecture.lowercased() == "arm64" ? "arm64" : "x64compatible"

    let qName = Self.escapeInnoQuotedParameter(displayName)
    let qExe = Self.escapeInnoQuotedParameter(executableFileName)
    let qIcon = Self.escapeInnoQuotedParameter(iconFileName)

    var lines: [String] = [
      "[Setup]",
      "AppId=\(setupAppID)",
      "AppName=\(setupName)",
      "AppVersion=\(setupVer)",
      "AppPublisher=\(setupPub)",
      "DefaultDirName={autopf}\\Serena\\\(setupName)",
      "DefaultGroupName=\(setupName)",
      "OutputBaseFilename=\(setupOut)",
      "SetupIconFile=\(setupIcon)",
      "Compression=lzma2",
      "SolidCompression=yes",
      "PrivilegesRequired=lowest",
      "ArchitecturesAllowed=\(archMode)",
      "ArchitecturesInstallIn64BitMode=\(archMode)",
      "UninstallDisplayIcon={app}\\\(setupExe)",
      "",
      "[Files]",
      "Source: \"\(qExe)\"; DestDir: \"{app}\"; Flags: ignoreversion",
      "Source: \"\(qExe).manifest\"; DestDir: \"{app}\"; Flags: ignoreversion",
      "Source: \"\(qIcon)\"; DestDir: \"{app}\"; Flags: ignoreversion",
      "Source: \"*.dll\"; DestDir: \"{app}\"; Flags: ignoreversion skipifsourcedoesntexist",
    ]
    for bundle in resourceBundleNames {
      let qBundle = Self.escapeInnoQuotedParameter(bundle)
      lines.append(
        "Source: \"\(qBundle)\\*\"; DestDir: \"{app}\\\(qBundle)\"; "
          + "Flags: ignoreversion recursesubdirs createallsubdirs"
      )
    }
    lines.append(contentsOf: [
      "",
      "[Icons]",
      "Name: \"{group}\\\(qName)\"; Filename: \"{app}\\\(qExe)\"; "
        + "IconFilename: \"{app}\\\(qIcon)\"",
      "Name: \"{autodesktop}\\\(qName)\"; Filename: \"{app}\\\(qExe)\"; "
        + "IconFilename: \"{app}\\\(qIcon)\"; Tasks: desktopicon",
      "",
      "[Tasks]",
      "Name: \"desktopicon\"; Description: \"Create a desktop shortcut\"; "
        + "GroupDescription: \"Additional icons:\"",
      "",
      "[Run]",
      "Filename: \"{app}\\\(qExe)\"; Description: \"Launch \(qName)\"; "
        + "Flags: nowait postinstall skipifsilent",
    ])
    return lines.joined(separator: "\n") + "\n"
  }

  /// Renders a Windows NSIS (`.nsi`) installer script including runtime `*.dll` and recursive
  /// resource bundle install/uninstall entries with strict NSIS variable/quote escaping.
  package static func renderNSISScript(
    productName: String,
    displayName: String,
    executableFileName: String,
    version: String,
    publisher: String? = nil,
    iconFileName: String,
    resourceBundleNames: [String] = []
  ) -> String {
    let safeName = Self.escapeNSISString(displayName)
    let safeVer = Self.escapeNSISString(version)
    let safePub = Self.escapeNSISString(Self.stripCNPrefix(publisher ?? displayName))
    let safeExe = Self.escapeNSISString(executableFileName)
    let safeIcon = Self.escapeNSISString(iconFileName)
    let safeOut = Self.escapeNSISString("\(productName)-\(version)-nsis-setup.exe")

    var lines: [String] = [
      "!define APP_NAME \"\(safeName)\"",
      "!define APP_VERSION \"\(safeVer)\"",
      "!define APP_PUBLISHER \"\(safePub)\"",
      "!define APP_EXE \"\(safeExe)\"",
      "",
      "Name \"${APP_NAME} ${APP_VERSION}\"",
      "OutFile \"\(safeOut)\"",
      "InstallDir \"$LOCALAPPDATA\\Programs\\\(safeName)\"",
      "Icon \"\(safeIcon)\"",
      "RequestExecutionLevel user",
      "",
      "Section \"Install\"",
      "  SetOutPath \"$INSTDIR\"",
      "  File \"\(safeExe)\"",
      "  File \"\(safeExe).manifest\"",
      "  File \"\(safeIcon)\"",
      "  File /nonfatal \"*.dll\"",
    ]
    for bundle in resourceBundleNames {
      let safeBundle = Self.escapeNSISString(bundle)
      lines.append("  SetOutPath \"$INSTDIR\\\(safeBundle)\"")
      lines.append("  File /r \"\(safeBundle)\\*.*\"")
    }
    if !resourceBundleNames.isEmpty {
      lines.append("  SetOutPath \"$INSTDIR\"")
    }
    lines.append(contentsOf: [
      "  WriteUninstaller \"$INSTDIR\\Uninstall.exe\"",
      "  CreateShortCut \"$SMPROGRAMS\\\(safeName).lnk\" \"$INSTDIR\\\(safeExe)\" \"\" "
        + "\"$INSTDIR\\\(safeIcon)\"",
      "SectionEnd",
      "",
      "Section \"Uninstall\"",
      "  Delete \"$SMPROGRAMS\\\(safeName).lnk\"",
      "  Delete \"$INSTDIR\\\(safeExe)\"",
      "  Delete \"$INSTDIR\\\(safeExe).manifest\"",
      "  Delete \"$INSTDIR\\\(safeIcon)\"",
      "  Delete \"$INSTDIR\\*.dll\"",
    ])
    for bundle in resourceBundleNames {
      let safeBundle = Self.escapeNSISString(bundle)
      lines.append("  RMDir /r \"$INSTDIR\\\(safeBundle)\"")
    }
    lines.append(contentsOf: [
      "  Delete \"$INSTDIR\\Uninstall.exe\"",
      "  RMDir \"$INSTDIR\"",
      "SectionEnd",
    ])
    return lines.joined(separator: "\n") + "\n"
  }
}

extension PackageArtifacts {
  private static func stripCNPrefix(_ text: String) -> String {
    let trimmed = Self.stripDesktopControls(text).trimmingASCIIWhitespace()
    if trimmed.uppercased().hasPrefix("CN=") {
      let rest = String(trimmed.dropFirst(3)).trimmingASCIIWhitespace()
      return rest.isEmpty ? trimmed : rest
    }
    return trimmed
  }

  private static func normalizeMSIXArchitecture(_ arch: String) -> String {
    switch arch.lowercased() {
    case "arm64", "aarch64":
      return "arm64"
    case "x86", "i386", "i686":
      return "x86"
    default:
      return "x64"
    }
  }

  /// Normalizes MSIX `Identity/@Name` to valid `[A-Za-z0-9.-]` characters (converting `_` to `-`).
  private static func normalizeMSIXIdentityName(_ raw: String) -> String {
    let cleaned = Self.stripDesktopControls(raw)
    var out = ""
    out.reserveCapacity(cleaned.utf8.count)
    for byte in cleaned.utf8 {
      let isAlphaNum =
        (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
      if isAlphaNum || byte == 0x2E || byte == 0x2D {
        out.unicodeScalars.append(Unicode.Scalar(byte))
      } else if byte == 0x5F {
        out.append("-")
      }
    }
    return out.isEmpty ? "dev.serena.app" : out
  }

  /// Escapes strings for Windows RC `.rc` literals (`\` -> `\\`, `"` -> `""`, controls stripped).
  private static func escapeRCString(_ raw: String) -> String {
    let cleaned = Self.stripDesktopControls(raw)
    var out = ""
    out.reserveCapacity(cleaned.utf8.count)
    for scalar in cleaned.unicodeScalars {
      if scalar == "\\" {
        out += "\\\\"
      } else if scalar == "\"" {
        out += "\"\""
      } else {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  /// Escapes unquoted Inno Setup `[Setup]` directive values (`{` -> `{{`, controls stripped;
  /// does NOT double `"`).
  private static func escapeInnoSetupDirectiveValue(_ raw: String) -> String {
    let cleaned = Self.stripDesktopControls(raw)
    var out = ""
    out.reserveCapacity(cleaned.utf8.count)
    for scalar in cleaned.unicodeScalars {
      if scalar == "{" {
        out += "{{"
      } else {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  /// Escapes double-quoted Inno Setup parameters (`"` -> `""`, `{` -> `{{`, controls stripped).
  private static func escapeInnoQuotedParameter(_ raw: String) -> String {
    let cleaned = Self.stripDesktopControls(raw)
    var out = ""
    out.reserveCapacity(cleaned.utf8.count)
    for scalar in cleaned.unicodeScalars {
      if scalar == "\"" {
        out += "\"\""
      } else if scalar == "{" {
        out += "{{"
      } else {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }

  /// Escapes strings for NSIS `.nsi` literals (`$` -> `$$`, `"` -> `$\"`, controls stripped).
  private static func escapeNSISString(_ raw: String) -> String {
    let cleaned = Self.stripDesktopControls(raw)
    var out = ""
    out.reserveCapacity(cleaned.utf8.count)
    for scalar in cleaned.unicodeScalars {
      if scalar == "$" {
        out += "$$"
      } else if scalar == "\"" {
        out += "$\\\""
      } else {
        out.unicodeScalars.append(scalar)
      }
    }
    return out
  }
}
