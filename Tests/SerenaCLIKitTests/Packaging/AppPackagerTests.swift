import ArgumentParser
import SerenaAppTooling
import SerenaCLIKit
import SerenaCore
import SerenaRender
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

private struct DecodedInfoPlist: Decodable {
  let developmentRegion: String
  let displayName: String
  let executable: String
  let iconFile: String
  let identifier: String
  let infoDictionaryVersion: String
  let name: String
  let packageType: String
  let shortVersionString: String
  let version: String
  let minimumSystemVersion: String
  let highResolutionCapable: Bool
  let supportsAutomaticGraphicsSwitching: Bool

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

@Suite("PackageOptions, Artifacts, Icon Synthesis & Dependency Audits")
struct AppPackagerTests {
  // MARK: - PackageOptions.parse

  @Test("PackageOptions defaults and complete flag parsing")
  func parseDefaultsAndFlags() throws {
    let defaults = try PackageOptions.parse([])
    #expect(defaults.product == nil)
    #expect(defaults.format == .hostDefault)
    #expect(defaults.outputDirectory == ".serena-dist")
    #expect(defaults.packagePath == ".")
    #expect(defaults.prebuiltBinaryPath == nil)
    #expect(defaults.bundleIdentifier == nil)
    #expect(defaults.displayName == nil)
    #expect(defaults.version == "0.1.0")
    #expect(defaults.buildNumber == "1")
    #expect(defaults.iconPath == nil)
    #expect(defaults.strip)
    #expect(!defaults.universal)
    #expect(!defaults.staticSwiftStdlib)
    #expect(!defaults.guiSubsystem)
    #expect(defaults.sign == .hostDefault)
    #expect(defaults.entitlementsPath == nil)
    #expect(defaults.notarizeProfile == nil)
    #expect(defaults.verify)
    #expect(!defaults.dryRun)
    #expect(!defaults.showHelp)

    let parsed = try PackageOptions.parse([
      "--product", "serena-studio",
      "--format=dmg",
      "--output", "/tmp/out",
      "--package-path=/tmp/repo",
      "--binary", "/tmp/bin/serena-studio",
      "--bundle-id", "dev.serena.studio",
      "--display-name=Serena Studio",
      "--version", "1.2.3-beta.1",
      "--build=42",
      "--icon", "/tmp/icon.svg",
      "--no-strip",
      "--universal",
      "--static-swift-stdlib",
      "--gui-subsystem",
      "--sign", "Developer ID Application: Acme Inc (TEAMID)",
      "--entitlements=/tmp/app.entitlements",
      "--notarize-profile", "acme-notary",
      "--no-verify",
      "--dry-run",
    ])
    #expect(parsed.product == "serena-studio")
    #expect(parsed.format == .dmg)
    #expect(parsed.outputDirectory == "/tmp/out")
    #expect(parsed.packagePath == "/tmp/repo")
    #expect(parsed.prebuiltBinaryPath == "/tmp/bin/serena-studio")
    #expect(parsed.bundleIdentifier == "dev.serena.studio")
    #expect(parsed.displayName == "Serena Studio")
    #expect(parsed.version == "1.2.3-beta.1")
    #expect(parsed.buildNumber == "42")
    #expect(parsed.iconPath == "/tmp/icon.svg")
    #expect(!parsed.strip)
    #expect(parsed.universal)
    #expect(parsed.staticSwiftStdlib)
    #expect(parsed.guiSubsystem)
    #expect(parsed.sign == .identity("Developer ID Application: Acme Inc (TEAMID)"))
    #expect(parsed.entitlementsPath == "/tmp/app.entitlements")
    #expect(parsed.notarizeProfile == "acme-notary")
    #expect(!parsed.verify)
    #expect(parsed.dryRun)
  }

  @Test("PackageOptions sign modes, toggle overrides, and help flag")
  func parseSignModesAndToggles() throws {
    let adHoc = try PackageOptions.parse(["--sign", "-", "--no-strip", "--strip"])
    #expect(adHoc.sign == .adHoc)
    #expect(adHoc.strip)

    let unsigned = try PackageOptions.parse(["--sign=NONE", "--no-verify", "--verify"])
    #expect(unsigned.sign == .none)
    #expect(unsigned.verify)

    let help = try PackageOptions.parse(["-h"])
    #expect(help.showHelp)
    let helpText = PackageCLIOptions.helpMessage()
    #expect(helpText.contains("--product"))
    #expect(helpText.contains("--format"))
    #expect(helpText.contains("--strip/--no-strip"))
    #expect(helpText.contains("--verify/--no-verify"))
  }

  @Test("PackageOptions rejects invalid flags, missing values, and unsafe names")
  func parseRejectsInvalidAndUnsafeInputs() {
    #expect(throws: PackageError.invalidFormat("zip")) {
      _ = try PackageOptions.parse(["--format", "zip"])
    }
    #expect(throws: PackageError.missingValue(flag: "--product")) {
      _ = try PackageOptions.parse(["--product"])
    }
    #expect(throws: PackageError.missingValue(flag: "--output")) {
      _ = try PackageOptions.parse(["--output="])
    }
    #expect(throws: PackageError.emptyValue(flag: "--output")) {
      _ = try PackageOptions.parse(["--output", ""])
    }
    #expect(throws: PackageError.unknownFlag("--bogus")) {
      _ = try PackageOptions.parse(["--bogus"])
    }
    #expect(throws: PackageError.unexpectedArgument("extra")) {
      _ = try PackageOptions.parse(["extra"])
    }

    let unsafeCases: [[String]] = [
      ["--product", "../evil"],
      ["--product", "a/b"],
      ["--product", "a\\b"],
      ["--product", "bad\u{0}name"],
      ["--display-name", ".."],
      ["--display-name", "-leading-dash"],
      ["--bundle-id", "com..acme"],
      ["--bundle-id", "com/acme"],
      ["--bundle-id", ".com.acme"],
      ["--version", "../1.0"],
      ["--build", "-1"],
      ["--output", "out\u{0}dir"],
    ]
    for args in unsafeCases {
      #expect(throws: PackageError.self) {
        _ = try PackageOptions.parse(args)
      }
    }
  }

  // MARK: - PackageArtifacts

  @Test("Info.plist XML escaping, PkgInfo bytes, and hardened entitlements")
  func macOSArtifactGenerators() throws {
    let plist = PackageArtifacts.renderInfoPlist(
      executable: "Serena<App>&1",
      bundleIdentifier: "dev.serena.app",
      displayName: "Serena \"Studio\" & 'Lab' <v1>",
      version: "0.2.0",
      buildNumber: "7",
      iconFileName: "AppIcon"
    )
    #expect(plist.contains("<string>Serena&lt;App&gt;&amp;1</string>"))
    #expect(plist.contains("&amp;"))
    #expect(plist.contains("&lt;v1&gt;"))

    let decoded = try PropertyListDecoder().decode(
      DecodedInfoPlist.self,
      from: Data(plist.utf8)
    )
    #expect(decoded.developmentRegion == "en")
    #expect(decoded.executable == "Serena<App>&1")
    #expect(decoded.displayName == "Serena \"Studio\" & 'Lab' <v1>")
    #expect(decoded.name == "Serena \"Studio\" & 'Lab' <v1>")
    #expect(decoded.identifier == "dev.serena.app")
    #expect(decoded.infoDictionaryVersion == "6.0")
    #expect(decoded.packageType == "APPL")
    #expect(decoded.shortVersionString == "0.2.0")
    #expect(decoded.version == "7")
    #expect(decoded.iconFile == "AppIcon")
    #expect(decoded.minimumSystemVersion == "27.0")
    #expect(decoded.highResolutionCapable)
    #expect(decoded.supportsAutomaticGraphicsSwitching)

    #expect(PackageArtifacts.pkgInfoBytes == Array("APPL????".utf8))
    #expect(PackageArtifacts.pkgInfoBytes.count == 8)

    let minimalEnt = PackageArtifacts.renderDefaultEntitlements(allowNetworkClient: false)
    #expect(!minimalEnt.contains("com.apple.security.network.client"))
    #expect(minimalEnt.contains("<dict/>"))
    let decodedMinimal = try PropertyListDecoder().decode(
      [String: Bool].self,
      from: Data(minimalEnt.utf8)
    )
    #expect(decodedMinimal.isEmpty)

    let netEnt = PackageArtifacts.renderDefaultEntitlements(allowNetworkClient: true)
    #expect(netEnt.contains("<key>com.apple.security.network.client</key>"))
    #expect(netEnt.contains("<true/>"))
    let decodedNet = try PropertyListDecoder().decode(
      [String: Bool].self,
      from: Data(netEnt.utf8)
    )
    #expect(decodedNet == ["com.apple.security.network.client": true])
  }

  @Test(
    "Linux FreeDesktop .desktop sanitization, AppRun single-quote escaping, and Windows manifest")
  func linuxAndWindowsArtifactGenerators() {
    let desktop = PackageArtifacts.renderDesktopEntry(
      displayName: "Serena\nExec=evil\rApp",
      executableName: "serena-studio",
      iconName: "dev.serena.studio",
      bundleIdentifier: "dev.serena.studio",
      categories: ["Development", "IDE"]
    )
    #expect(desktop.contains("[Desktop Entry]"))
    #expect(desktop.contains("Name=SerenaExec=evilApp"))
    #expect(!desktop.contains("\nExec=evil"))
    #expect(desktop.contains("Exec=serena-studio"))
    #expect(desktop.contains("Categories=Development;IDE;"))
    #expect(desktop.contains("StartupWMClass=dev.serena.studio"))

    let appRun = PackageArtifacts.renderAppRun(executableName: "my'app$name")
    #expect(appRun.hasPrefix("#!/bin/sh\n"))
    #expect(appRun.contains("exec \"$HERE/usr/bin/\"'my'\\''app$name' \"$@\""))

    let manifest = PackageArtifacts.renderWindowsManifest(
      displayName: "Serena <Studio> & Co",
      version: "0.2.5-beta.1",
      bundleIdentifier: "dev.serena.studio"
    )
    #expect(manifest.contains("version=\"0.2.5.0\""))
    #expect(manifest.contains("<description>Serena &lt;Studio&gt; &amp; Co</description>"))
    #expect(manifest.contains(">PerMonitorV2</dpiAwareness>"))
    #expect(manifest.contains(">UTF-8</activeCodePage>"))
    #expect(manifest.contains(">true</longPathAware>"))
  }
}

@Suite("Icon Synthesis, Dependency Audits & Dry-Run Planning")
struct PackageIconAndAuditTests {
  // MARK: - PackageIconSynthesizer

  @Test("Default procedural icon encodes valid multi-resolution .icns with decodable PNG chunks")
  func proceduralIconAndICNSChunks() throws {
    let icon = PackageIconSynthesizer.synthesizeDefaultIcon(size: 256)
    #expect(icon.width == 256)
    #expect(icon.height == 256)
    #expect(icon.pixel(x: 0, y: 0).a == 0)
    #expect(icon.pixel(x: 128, y: 128).a == 255)

    let icns = PackageIconSynthesizer.encodeICNS(from: icon)
    #expect(PackageIconSynthesizer.isValidICNS(icns))
    let chunks = try #require(PackageIconSynthesizer.extractICNSChunks(icns))
    let fourCCs = chunks.map(\.fourCC)
    #expect(
      fourCCs == [
        "icp4", "icp5", "icp6", "ic07", "ic08", "ic09", "ic10", "ic11", "ic12", "ic13", "ic14",
      ]
    )

    let expectedDims: [(String, Int)] = [
      ("ic07", 128),
      ("ic08", 256),
      ("ic09", 512),
      ("ic10", 1_024),
    ]
    for (tag, expectedDim) in expectedDims {
      let chunk = try #require(chunks.first(where: { $0.fourCC == tag }))
      let decoded = try PNGCodec.decode(chunk.payload)
      #expect(decoded.width == expectedDim)
      #expect(decoded.height == expectedDim)
      #expect(decoded.pixel(x: expectedDim / 2, y: expectedDim / 2).a == 255)
    }

    let passthrough = try PackageIconSynthesizer.encodeICNS(fromEncodedImage: icns)
    #expect(passthrough == icns)

    let badICNS: [UInt8] = [0x69, 0x63, 0x6E, 0x73, 0x00, 0x00, 0x00, 0x99, 0x00, 0x00]
    #expect(!PackageIconSynthesizer.isValidICNS(badICNS))
    #expect(throws: PackageError.self) {
      _ = try PackageIconSynthesizer.encodeICNS(fromEncodedImage: badICNS)
    }
  }

  @Test("SVG input synthesizes valid .icns and 256x256 FreeDesktop PNG")
  func svgIconToICNSAndPNG() throws {
    let svg = """
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
        <rect x="4" y="4" width="56" height="56" rx="12" fill="#2563EB"/>
        <circle cx="32" cy="32" r="16" fill="#FFFFFF"/>
      </svg>
      """
    let svgBytes = Array(svg.utf8)

    let icns = try PackageIconSynthesizer.encodeICNS(fromEncodedImage: svgBytes)
    #expect(PackageIconSynthesizer.isValidICNS(icns))
    let chunks = try #require(PackageIconSynthesizer.extractICNSChunks(icns))
    let ic08 = try #require(chunks.first(where: { $0.fourCC == "ic08" }))
    let decodedICNS = try PNGCodec.decode(ic08.payload)
    #expect(decodedICNS.width == 256)
    #expect(decodedICNS.height == 256)
    #expect(decodedICNS.pixel(x: 128, y: 128).r > 240)

    let linuxPNG = try PackageIconSynthesizer.encodeFreeDesktopPNG(
      fromEncodedImage: svgBytes,
      size: 256
    )
    let decodedPNG = try PNGCodec.decode(linuxPNG)
    #expect(decodedPNG.width == 256)
    #expect(decodedPNG.height == 256)
    #expect(decodedPNG.pixel(x: 128, y: 128).r > 240)

    let fromICNS = try PackageIconSynthesizer.encodeFreeDesktopPNG(
      fromEncodedImage: icns,
      size: 256
    )
    let decodedFromICNS = try PNGCodec.decode(fromICNS)
    #expect(decodedFromICNS.width == 256)
    #expect(decodedFromICNS.height == 256)
  }

  // MARK: - DynamicDependencyAudit & Manifest Parsing

  @Test("otool -L audit distinguishes system, bundle-relative, and external leaks")
  func otoolAuditClassification() {
    let cleanOtool = """
      /tmp/SerenaStudio.app/Contents/MacOS/serena-studio:
      \t/System/Library/Frameworks/Metal.framework/Versions/A/Metal (compatibility version 1.0.0)
      \t/System/Library/Frameworks/Cocoa.framework/Versions/A/Cocoa (compatibility version 1.0.0)
      \t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)
      \t@rpath/libCustom.dylib (compatibility version 1.0.0)
      \t@executable_path/../Frameworks/libHelper.dylib (compatibility version 1.0.0)
      """
    let cleanReport = DynamicDependencyAudit.parseOtoolOutput(
      cleanOtool,
      binaryPath: "/tmp/SerenaStudio.app/Contents/MacOS/serena-studio"
    )
    #expect(cleanReport.isPure)
    #expect(cleanReport.systemDependencies.count == 3)
    #expect(cleanReport.bundleRelativeDependencies.count == 2)
    #expect(cleanReport.externalDependencies.isEmpty)

    let leakyOtool = """
      /tmp/MyApp:
      \t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)
      \t/opt/homebrew/opt/sdl3/lib/libSDL3.0.dylib (compatibility version 1.0.0)
      \t/Users/example/project/.build/release/libLocal.dylib (compatibility version 1.0.0)
      """
    let leakyReport = DynamicDependencyAudit.parseOtoolOutput(leakyOtool, binaryPath: "/tmp/MyApp")
    #expect(!leakyReport.isPure)
    #expect(
      leakyReport.externalDependencies == [
        "/opt/homebrew/opt/sdl3/lib/libSDL3.0.dylib",
        "/Users/example/project/.build/release/libLocal.dylib",
      ])
  }

  @Test("ldd audit distinguishes Linux OS/Swift runtime libs from forbidden hard dependencies")
  func lddAuditClassification() {
    let cleanLdd = """
      \tlinux-vdso.so.1 (0x00007ffc3b3f0000)
      \tlibm.so.6 => /lib/x86_64-linux-gnu/libm.so.6 (0x00007f01)
      \tlibdl.so.2 => /lib/x86_64-linux-gnu/libdl.so.2 (0x00007f02)
      \tlibpthread.so.0 => /lib/x86_64-linux-gnu/libpthread.so.0 (0x00007f03)
      \tlibc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x00007f04)
      \t/lib64/ld-linux-x86-64.so.2 (0x00007f05)
      \tlibswiftCore.so => /usr/lib/swift/linux/libswiftCore.so (0x00007f06)
      \tlibBlocksRuntime.so => /usr/lib/swift/linux/libBlocksRuntime.so (0x00007f07)
      \tlibFoundationEssentials.so => /usr/lib/swift/linux/libFoundationEssentials.so (0x00007f09)
      """
    let cleanReport = DynamicDependencyAudit.parseLddOutput(cleanLdd)
    #expect(cleanReport.isPure)
    #expect(cleanReport.systemDependencies.count == 9)

    let staticReport = DynamicDependencyAudit.parseLddOutput("\tstatically linked\n")
    #expect(staticReport.isPure)

    let leakyLdd = """
      \tlibc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x00007f01)
      \tlibSDL3.so.0 => /usr/lib/x86_64-linux-gnu/libSDL3.so.0 (0x00007f02)
      \tlibwgpu_native.so => /home/runner/work/serena/.build/release/libwgpu_native.so (0x00007f03)
      \tlibwayland-client.so.0 => /lib/x86_64-linux-gnu/libwayland-client.so.0 (0x00007f04)
      \tlibX11.so.6 => /lib/x86_64-linux-gnu/libX11.so.6 (0x00007f05)
      \tlibdispatch.so => /usr/lib/swift/linux/libdispatch.so (0x00007f06)
      \tlib_FoundationICU.so => /usr/lib/swift/linux/lib_FoundationICU.so (0x00007f07)
      \tlibmissing.so => not found
      """
    let leakyReport = DynamicDependencyAudit.parseLddOutput(leakyLdd)
    #expect(!leakyReport.isPure)
    #expect(leakyReport.externalDependencies.count == 7)
  }

  @Test("SwiftPM dump-package JSON parsing detects executable products and target fallback")
  func dumpPackageJSONDetection() throws {
    let singleProductJSON = """
      {
        "products": [
          { "name": "MyLib", "type": { "library": ["automatic"] } },
          { "name": "my-app", "type": { "executable": null } }
        ],
        "targets": []
      }
      """
    #expect(
      try AppPackager.parseExecutableProducts(fromDumpPackageJSON: singleProductJSON) == ["my-app"])

    let targetOnlyJSON = """
      {
        "products": [],
        "targets": [
          { "name": "StarterApp", "type": "executable" }
        ]
      }
      """
    #expect(
      try AppPackager.parseExecutableProducts(fromDumpPackageJSON: targetOnlyJSON) == ["StarterApp"]
    )
  }

  @Test("Dry-run computes plans across all 6 package formats without mutating disk")
  func dryRunAcrossAllFormats() async throws {
    let nonExistentOut = "/tmp/serena-dry-run-\(UInt32.random(in: 100_000...999_999))"
    for format in PackageFormat.allCases {
      let options = PackageOptions(
        product: "demo-app",
        format: format,
        outputDirectory: nonExistentOut,
        displayName: "DemoApp",
        dryRun: true
      )
      let result = try await AppPackager.package(options)
      #expect(result.productName == "demo-app")
      #expect(result.format == format)
      #expect(result.artifactPath.hasPrefix(nonExistentOut))
      #expect(!result.dryRunPlan.isEmpty)
      #expect(!result.signed)
      #expect(!result.verified)
      #expect(!POSIXFileIO.fileExists(at: nonExistentOut))
    }
  }
}
