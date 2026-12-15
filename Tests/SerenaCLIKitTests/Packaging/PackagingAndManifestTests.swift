import SerenaCore
import SerenaRender
import Testing

@testable import SerenaCLIKit

internal enum PackagingTestSupport {
  static func makeTempDir(prefix: String) throws -> String {
    let pid = CoreAtomicFileIO.currentProcessID()
    let token = UInt32.random(in: 100_000...999_999)
    let dir = PackageFileSystem.joinPath(
      POSIXFileIO.temporaryDirectory,
      "serena-p42-\(prefix)-\(pid)-\(token)"
    )
    try PackageFileSystem.createDirectory(at: dir)
    return dir
  }

  static func removeTree(_ path: String) {
    try? PackageFileSystem.removeItemIfExists(at: path)
  }

  static func sampleFullManifestJSON() -> String {
    """
    {
      "$schema": "https://serena.dev/schemas/serena.json",
      "name": "AcmeStudio",
      "product": "acme-studio",
      "displayName": "Acme Studio",
      "bundleId": "com.acme.studio",
      "version": "2.4.0",
      "build": "42",
      "icon": "Assets/icon.png",
      "minimumOSVersion": "27.0",
      "category": "public.app-category.developer-tools",
      "lsUIElement": false,
      "urlSchemes": [
        { "name": "Acme Deep Link", "schemes": ["acme", "acme-dev"], "role": "Viewer" }
      ],
      "documentTypes": [
        {
          "name": "Acme Project",
          "role": "Editor",
          "extensions": ["acmeproj"],
          "contentTypes": ["com.acme.project"],
          "mimeTypes": ["application/x-acme-project"],
          "iconFile": "DocIcon"
        }
      ],
      "privacyDescriptions": {
        "NSMicrophoneUsageDescription": "Voice commands"
      },
      "sparkle": {
        "feedURL": "https://updates.acme.example/appcast.xml",
        "publicEDKey": "ED25519_PUBLIC_KEY_SAMPLE"
      },
      "entitlements": "Config/app.entitlements",
      "infoPlistMerge": "Config/Extra.plist",
      "desktopCategories": ["Development", "IDE"],
      "startupWMClass": "com.acme.studio",
      "traits": ["SerenaMetal", "BundledSDL3"],
      "disableDefaultTraits": true,
      "staticSwiftStdlib": true,
      "guiSubsystem": true,
      "windowsPublisher": "CN=Acme Inc",
      "copyright": "Copyright 2026 Acme Inc"
    }
    """
  }
}

@Suite("App Manifest, Packaging Correctness & Audits")
struct PackagingAndManifestTests {
  // MARK: - 1. serena.json App Manifest & Traits

  @Test("SerenaAppManifest parses all schema fields, auto-discovers, and respects CLI overrides")
  func manifestParsingAutoDiscoveryAndOverrides() async throws {
    let root = try PackagingTestSupport.makeTempDir(prefix: "manifest")
    defer { PackagingTestSupport.removeTree(root) }

    let manifestPath = PackageFileSystem.joinPath(root, "serena.json")
    try POSIXFileIO.writeUTF8(PackagingTestSupport.sampleFullManifestJSON(), to: manifestPath)

    let parsedManifest = try SerenaAppManifest.load(from: manifestPath)
    #expect(parsedManifest.name == "AcmeStudio")
    #expect(parsedManifest.product == "acme-studio")
    #expect(parsedManifest.displayName == "Acme Studio")
    #expect(parsedManifest.bundleId == "com.acme.studio")
    #expect(parsedManifest.version == "2.4.0")
    #expect(parsedManifest.build == "42")
    #expect(parsedManifest.minimumOSVersion == "27.0")
    #expect(parsedManifest.category == "public.app-category.developer-tools")
    #expect(parsedManifest.lsUIElement == false)
    #expect(parsedManifest.urlSchemes?.first?.schemes == ["acme", "acme-dev"])
    #expect(parsedManifest.documentTypes?.first?.extensions == ["acmeproj"])
    #expect(parsedManifest.privacyDescriptions?["NSMicrophoneUsageDescription"] == "Voice commands")
    #expect(parsedManifest.sparkle?.feedURL == "https://updates.acme.example/appcast.xml")
    #expect(parsedManifest.desktopCategories == ["Development", "IDE"])
    #expect(parsedManifest.startupWMClass == "com.acme.studio")
    #expect(parsedManifest.traits == ["SerenaMetal", "BundledSDL3"])
    #expect(parsedManifest.disableDefaultTraits == true)
    #expect(parsedManifest.staticSwiftStdlib == true)
    #expect(parsedManifest.guiSubsystem == true)
    #expect(parsedManifest.windowsPublisher == "CN=Acme Inc")
    #expect(parsedManifest.copyright == "Copyright 2026 Acme Inc")

    // Auto-discovery via --package-path loads serena.json and resolves relative paths.
    let autoDiscovered = try PackageOptions.parse(["--package-path", root, "--dry-run"])
    #expect(autoDiscovered.product == "acme-studio")
    #expect(autoDiscovered.displayName == "Acme Studio")
    #expect(autoDiscovered.bundleIdentifier == "com.acme.studio")
    #expect(autoDiscovered.version == "2.4.0")
    #expect(autoDiscovered.buildNumber == "42")
    #expect(autoDiscovered.iconPath == PackageFileSystem.joinPath(root, "Assets/icon.png"))
    #expect(
      autoDiscovered.entitlementsPath == PackageFileSystem.joinPath(root, "Config/app.entitlements")
    )
    #expect(autoDiscovered.traits == ["SerenaMetal", "BundledSDL3"])
    #expect(autoDiscovered.disableDefaultTraits)
    #expect(autoDiscovered.staticSwiftStdlib)
    #expect(autoDiscovered.guiSubsystem)

    // CLI flags ALWAYS win over serena.json, including when CLI passes default "0.1.0" / "1".
    let overridden = try PackageOptions.parse([
      "--manifest", manifestPath,
      "--product", "override-prod",
      "--display-name", "Override App",
      "--bundle-id", "dev.override.app",
      "--version", "0.1.0",
      "--build", "1",
      "--traits", "BundledWGPU,BundledAccessKit",
      "--dry-run",
    ])
    #expect(overridden.product == "override-prod")
    #expect(overridden.displayName == "Override App")
    #expect(overridden.bundleIdentifier == "dev.override.app")
    #expect(overridden.version == "0.1.0")
    #expect(overridden.buildNumber == "1")
    #expect(overridden.traits == ["BundledWGPU", "BundledAccessKit"])

    // Dry-run and releaseBuildArguments include --disable-default-traits and --traits.
    let dryRun = try await AppPackager.package(autoDiscovered)
    #expect(dryRun.productName == "acme-studio")
    #expect(dryRun.dryRunPlan.first?.contains("--disable-default-traits") == true)
    #expect(dryRun.dryRunPlan.first?.contains("--traits SerenaMetal,BundledSDL3") == true)

    let context = try await AppPackager.resolveContext(for: autoDiscovered)
    let (buildArgs, showPathArgs) = AppPackager.releaseBuildArguments(for: context)
    #expect(buildArgs.contains("--disable-default-traits"))
    #expect(buildArgs.contains("--traits"))
    #expect(buildArgs.contains("SerenaMetal,BundledSDL3"))
    #expect(showPathArgs.contains("--disable-default-traits"))
    #expect(showPathArgs.contains("SerenaMetal,BundledSDL3"))
  }

  @Test("SerenaAppManifest strictly rejects invalid JSON, unknown keys, and missing explicit path")
  func manifestStrictValidationRejections() {
    let invalidPayloads: [String] = [
      "{ not valid json",
      "[\"not\", \"an\", \"object\"]",
      "{\"bundelId\": \"com.acme.typo\"}",
      "{\"version\": 123}",
      "{\"sparkle\": {\"feedURL\": \"https://x\", \"publicEDKey\": \"k\", \"extra\": 1}}",
      "{\"urlSchemes\": [{\"schemes\": []}]}",
      "{\"urlSchemes\": [{\"schemes\": [\"acme\"], \"bogus\": true}]}",
      "{\"traits\": [\"--evil-flag\"]}",
    ]
    for payload in invalidPayloads {
      #expect(throws: PackageError.self) {
        _ = try SerenaAppManifest.parse(payload)
      }
    }

    #expect(throws: PackageError.self) {
      _ = try PackageOptions.parse(["--manifest", "/tmp/does-not-exist-serena-manifest.json"])
    }
    #expect(throws: PackageError.self) {
      _ = try PackageOptions.parse(["--traits", ""])
    }
    #expect(throws: PackageError.self) {
      _ = try PackageOptions.parse(["--traits", "SerenaMetal,,BundledSDL3"])
    }
  }

  // MARK: - 2. macOS DMG Offline Gatekeeper Order & Arch-Aware Windows Naming

  @Test("macOS submits a single DMG then staples both release artifacts")
  func macOSDMGSubmitsOnceAndStaplesBoth() async throws {
    let options = PackageOptions(
      product: "demo-app",
      format: .dmg,
      outputDirectory: "/tmp/serena-dmg-plan-check",
      displayName: "DemoApp",
      sign: .identity("Developer ID Application: Acme Inc (TEAMID)"),
      notarizeProfile: "acme-notary",
      dryRun: true
    )
    let result = try await AppPackager.package(options)
    let plan = result.dryRunPlan

    let appNotarizeIdx = try #require(
      plan.firstIndex {
        $0.contains("DemoApp.app") && $0.contains("notarytool") && $0.contains("staple")
      }
    )
    let hdiutilIdx = try #require(plan.firstIndex { $0.contains("hdiutil") })
    let dmgNotarizeIdx = try #require(
      plan.firstIndex {
        $0.contains("DemoApp.dmg") && $0.contains("notarytool") && $0.contains("staple")
      }
    )
    #expect(appNotarizeIdx == dmgNotarizeIdx)
    #expect(plan.count(where: { $0.contains("notarytool") }) == 1)
    #expect(hdiutilIdx < dmgNotarizeIdx)
  }

  @Test("Windows artifact naming uses arch-aware arm64 vs x86_64 suffix")
  func windowsArchAwareArtifactNaming() async throws {
    let options = PackageOptions(
      product: "win-app",
      format: .portableWin,
      outputDirectory: "/tmp/serena-win-arch-plan",
      displayName: "WinApp",
      dryRun: true
    )
    let result = try await AppPackager.package(options)
    #if arch(arm64)
      #expect(WindowsPackager.windowsArchLabel == "arm64")
      #expect(result.artifactPath == "/tmp/serena-win-arch-plan/WinApp-windows-arm64")
    #else
      #expect(WindowsPackager.windowsArchLabel == "x86_64")
      #expect(result.artifactPath == "/tmp/serena-win-arch-plan/WinApp-windows-x86_64")
    #endif
  }

  // MARK: - 3. Strict Linux ldd Audit & Windows COFF Imports Audit

  @Test("Linux ldd rejects lib_FoundationICU & libdispatch while allowing swiftly Swift runtime")
  func strictLinuxLddAndSwiftlyToolchainAudit() {
    let swiftlyDir = "/home/dev/.local/share/swiftly/toolchains/6.4.0/usr/lib/swift/linux"
    let sysSwift = "/usr/lib/swift/linux"
    let forbiddenLdd = """
      \tlibc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x00007f01)
      \tlib_FoundationICU.so => \(swiftlyDir)/lib_FoundationICU.so (0x00007f02)
      \tlibFoundationInternationalization.so => \(sysSwift)/libFoundationInternationalization.so
      \tlibFoundation.so => \(sysSwift)/libFoundation.so (0x00007f04)
      \tlibdispatch.so => /home/dev/dist/App.AppDir/usr/lib/libdispatch.so (0x00007f05)
      """
    let forbiddenReport = DynamicDependencyAudit.parseLddOutput(
      forbiddenLdd,
      bundleLibraryPrefix: "/home/dev/dist/App.AppDir/usr/lib"
    )
    #expect(!forbiddenReport.isPure)
    #expect(forbiddenReport.externalDependencies.count == 4)

    let aliceSwiftly = "/home/alice/.local/share/swiftly/toolchains/6.4.0/usr/lib/swift/linux"
    let aliceDotSwiftly = "/home/alice/.swiftly/toolchains/6.4.0/usr/lib/swift/linux"
    let customSwiftly = "/opt/custom-swiftly/toolchains/6.4.0/usr/lib/swift/linux"
    let swiftlyLdd = """
      \tlinux-vdso.so.1 (0x00007ffc3b3f0000)
      \tlibc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x00007f01)
      \tlibswiftCore.so => \(aliceSwiftly)/libswiftCore.so (0x00007f02)
      \tlibFoundationEssentials.so => \(aliceDotSwiftly)/libFoundationEssentials.so (0x00007f03)
      \tlibBlocksRuntime.so => \(customSwiftly)/libBlocksRuntime.so (0x00007f04)
      """
    let swiftlyClean = DynamicDependencyAudit.parseLddOutput(
      swiftlyLdd,
      swiftlyHomeDir: "/opt/custom-swiftly"
    )
    #expect(swiftlyClean.isPure)
    #expect(swiftlyClean.systemDependencies.count == 5)

    // Still reject arbitrary /home/ vendor libs, non-Swift libs in swiftly, and .. traversal.
    let sneakyLdd = """
      \tlibfoo.so => /home/user/vendor/libfoo.so (0x00007f01)
      \tlibbar.so => /home/user/.local/share/swiftly/toolchains/6.4.0/usr/lib/libbar.so (0x00007f02)
      \tlibswiftCore.so => /home/user/.swiftly/../../evil/libswiftCore.so (0x00007f03)
      """
    let sneakyReport = DynamicDependencyAudit.parseLddOutput(sneakyLdd)
    #expect(!sneakyReport.isPure)
    #expect(sneakyReport.externalDependencies.count == 3)
  }

  @Test("Windows COFF requires recognizable imports, even when only system DLLs are linked")
  func windowsCOFFRequiresRecognizedImports() throws {
    let failure = PackageError.verificationFailed(reason: "No Windows COFF imports recognized")
    for output in [
      "", "Das Abbild hat folgende Abhängigkeiten:\r\nswiftCore.dll\r\n", "Import {\n}",
    ] {
      #expect(throws: failure) { try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(output) }
    }
    let output = "Image has the following dependencies:\r\nCOMBASE.dll\r\n"
    let report = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(output)
    #expect(report.isPure)
    #expect(report.systemDependencies == ["COMBASE.dll"])
  }

  @Test("Windows COFF accepts COM and bundled Swift DLLs case-insensitively, not unknown DLLs")
  func windowsCOFFCombaseClassification() throws {
    let imports =
      "Image has the following dependencies:\r\n"
      + "  ComBase.DLL\r\n  swiftCore.dll\r\n  combase vendor.dll  \r\nSummary"
    let report = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
      imports, bundledLibraries: ["SWIFTCORE.DLL"]
    )
    #expect(report.systemDependencies == ["ComBase.DLL"])
    #expect(report.bundleRelativeDependencies == ["swiftCore.dll"])
    #expect(report.externalDependencies == ["combase vendor.dll"])
    #expect(!report.isPure)

    let unbundled = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(imports)
    #expect(unbundled.externalDependencies == ["swiftCore.dll", "combase vendor.dll"])
  }

  @Test("Windows COFF imports parser handles llvm-readobj and dumpbin outputs")
  func windowsCOFFImportsAuditParsing() throws {
    let readobjOutput = """
      File: DemoApp.exe
      Format: COFF-x86-64
      Import {
        Name: KERNEL32.dll
        Symbol: ExitProcess (123)
      }
      Import {
        Name: api-ms-win-crt-runtime-l1-1-0.dll
        Symbol: _initterm (10)
      }
      Import {
        Name: swiftCore.dll
        Symbol: swift_allocObject (55)
      }
      DelayImport {
        Name: D3D12.dll
      }
      Import {
        Name: custom_vendor.dll
      }
      """
    let withBundled = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
      readobjOutput, bundledLibraries: ["swiftCore.dll"]
    )
    #expect(!withBundled.isPure)
    #expect(
      withBundled.systemDependencies == [
        "KERNEL32.dll", "api-ms-win-crt-runtime-l1-1-0.dll", "D3D12.dll",
      ]
    )
    #expect(withBundled.bundleRelativeDependencies == ["swiftCore.dll"])
    #expect(withBundled.externalDependencies == ["custom_vendor.dll"])

    let dumpbinOutput = """
      Microsoft (R) COFF/PE Dumper Version 14.40.33811.0
      Dump of file DemoApp.exe
      File Type: EXECUTABLE IMAGE

        Image has the following dependencies:

          KERNEL32.dll
          USER32.dll
          swiftCore.dll
          FoundationEssentials.dll

        Image has the following delay load dependencies:

          SHELL32.dll

        Summary
      """
    let dumpbinPure = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
      dumpbinOutput, bundledLibraries: ["swiftCore.dll", "FoundationEssentials.dll"]
    )
    #expect(dumpbinPure.isPure)
    #expect(dumpbinPure.systemDependencies == ["KERNEL32.dll", "USER32.dll", "SHELL32.dll"])
    #expect(
      dumpbinPure.bundleRelativeDependencies == ["swiftCore.dll", "FoundationEssentials.dll"]
    )

    let forbiddenDumpbin = """
        Image has the following dependencies:
          KERNEL32.dll
          SDL3.dll
          wgpu_native.dll
        Summary
      """
    let forbiddenWin = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
      forbiddenDumpbin, bundledLibraries: ["SDL3.dll", "wgpu_native.dll"]
    )
    #expect(!forbiddenWin.isPure)
    #expect(forbiddenWin.externalDependencies == ["SDL3.dll", "wgpu_native.dll"])
  }
}

@Suite("Manifest and package validation")
struct PackagingValidationTests {
  @Test("Blocker 4: Windows COFF parser handles nested DelayImport blocks and rejects ICU/dispatch")
  func windowsCOFFNestedDelayImportAndForbiddenDLLs() throws {
    let nestedReadobj = """
      File: SerenaApp.exe
      Format: COFF-x86-64
      Import {
        Name: KERNEL32.dll
        Symbol: ExitProcess (123)
      }
      DelayImport {
        Name: SHELL32.dll
        Attributes: 0x1
        Import {
          Symbol: ShellExecuteW (210)
          Address: 0x140001234
        }
        Import {
          Name: ignored_nested_name.dll
          Symbol: NestedSym (1)
        }
      }
      Import {
        Name: _FoundationICU.dll
      }
      Import {
        Name: Foundation.dll
      }
      Import {
        Name: dispatch.dll
      }
      Import {
        Name: FoundationEssentials.dll
      }
      Import {
        Name: swiftCore.dll
      }
      """
    let bundled = [
      "_FoundationICU.dll", "Foundation.dll", "dispatch.dll",
      "FoundationEssentials.dll", "swiftCore.dll",
    ]
    let report = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
      nestedReadobj, bundledLibraries: bundled
    )
    #expect(!report.isPure)
    #expect(report.systemDependencies == ["KERNEL32.dll", "SHELL32.dll"])
    #expect(report.bundleRelativeDependencies == ["FoundationEssentials.dll", "swiftCore.dll"])
    #expect(
      report.externalDependencies == ["_FoundationICU.dll", "Foundation.dll", "dispatch.dll"]
    )

    #expect(DynamicDependencyAudit.isWindowsForbiddenDLL("_FoundationICU.dll"))
    #expect(DynamicDependencyAudit.isWindowsForbiddenDLL("Foundation.dll"))
    #expect(DynamicDependencyAudit.isWindowsForbiddenDLL("dispatch.dll"))
    #expect(DynamicDependencyAudit.isWindowsForbiddenDLL("libdispatch.dll"))
    #expect(DynamicDependencyAudit.isWindowsForbiddenDLL("libSDL3.dll"))
    #expect(DynamicDependencyAudit.isWindowsForbiddenDLL("libwgpu_native.dll"))
    #expect(DynamicDependencyAudit.isWindowsForbiddenDLL("libaccesskit.dll"))
    #expect(!DynamicDependencyAudit.isWindowsForbiddenDLL("FoundationEssentials.dll"))
    #expect(!DynamicDependencyAudit.isWindowsForbiddenDLL("swiftCore.dll"))
  }

  @Test("Blocker 5: Linux ldd blocks resolved basename spoofing, .. traversal, and root home")
  func linuxLddBypassHardening() {
    let bundleLib = "/home/dev/dist/App.AppDir/usr/lib"
    let bypassLdd = """
      \tlibswiftCore.so => /home/attacker/.local/share/swiftly/libevil.so (0x00007f01)
      \tlibfoo.so => \(bundleLib)/../../evil/libfoo.so (0x00007f02)
      \tlibfoo2.so => \(bundleLib)/libdispatch.so (0x00007f03)
      """
    let bypassReport = DynamicDependencyAudit.parseLddOutput(
      bypassLdd,
      bundleLibraryPrefix: bundleLib
    )
    #expect(!bypassReport.isPure)
    #expect(bypassReport.externalDependencies.count == 3)
    #expect(bypassReport.bundleRelativeDependencies.isEmpty)

    let rootHomeReport = DynamicDependencyAudit.parseLddOutput(
      "\tlibswiftFake.so => /tmp/libswiftFake.so (0x00007f04)\n",
      swiftlyHomeDir: "/"
    )
    #expect(!rootHomeReport.isPure)
    #expect(rootHomeReport.externalDependencies == ["/tmp/libswiftFake.so"])
  }

  @Test("Blocker 7: Manifest validates nested fields, post-init mutations, --no-* & manifest dir")
  func manifestNestedValidationPostInitMutationsAndRelativePaths() throws {
    let invalidPayloads: [String] = [
      "{\"$schema\": 42}",
      "{\"urlSchemes\": [{\"name\": \"bad\\nname\", \"schemes\": [\"acme\"]}]}",
      "{\"urlSchemes\": [{\"role\": \"bad\\trole\", \"schemes\": [\"acme\"]}]}",
      "{\"documentTypes\": [{\"name\": \"Doc\", \"iconFile\": \"../evil\"}]}",
      "{\"documentTypes\": [{\"name\": \"Doc\", \"extensions\": [\"txt\\n\"]}]}",
      "{\"documentTypes\": [{\"name\": \"Doc\", \"mimeTypes\": [\"text/plain\\u0000\"]}]}",
      "{\"documentTypes\": [{\"name\": \"Doc\", \"role\": \"Editor\\r\"}]}",
      "{\"desktopCategories\": [\"Development;Evil\"]}",
      "{\"desktopCategories\": [\"Dev\\tTools\"]}",
      "{\"startupWMClass\": \"dev.serena\\tbad\"}",
    ]
    for payload in invalidPayloads {
      #expect(throws: PackageError.self) {
        _ = try SerenaAppManifest.parse(payload)
      }
    }

    let root = try PackagingTestSupport.makeTempDir(prefix: "b7-manifest")
    defer { PackagingTestSupport.removeTree(root) }

    let pkgDir = PackageFileSystem.joinPath(root, "pkg")
    let cfgDir = PackageFileSystem.joinPath(root, "config")
    try PackageFileSystem.createDirectory(at: pkgDir)
    try PackageFileSystem.createDirectory(at: cfgDir)

    let manifestPath = PackageFileSystem.joinPath(cfgDir, "serena.json")
    try POSIXFileIO.writeUTF8(PackagingTestSupport.sampleFullManifestJSON(), to: manifestPath)

    // Relative paths resolve against manifest's parent dir (config/), not packagePath (pkg/).
    let parsedWithExternalManifest = try PackageOptions.parse([
      "--package-path", pkgDir,
      "--manifest", manifestPath,
      "--no-static-swift-stdlib",
      "--no-gui-subsystem",
      "--no-disable-default-traits",
      "--dry-run",
    ])
    #expect(
      parsedWithExternalManifest.iconPath == PackageFileSystem.joinPath(cfgDir, "Assets/icon.png")
    )
    #expect(
      parsedWithExternalManifest.entitlementsPath
        == PackageFileSystem.joinPath(cfgDir, "Config/app.entitlements")
    )
    #expect(
      parsedWithExternalManifest.manifest?.infoPlistMerge
        == PackageFileSystem.joinPath(cfgDir, "Config/Extra.plist")
    )
    #expect(!parsedWithExternalManifest.staticSwiftStdlib)
    #expect(!parsedWithExternalManifest.guiSubsystem)
    #expect(!parsedWithExternalManifest.disableDefaultTraits)

    // Post-init property mutations always beat serena.json.
    var mutated = PackageOptions(packagePath: cfgDir)
    mutated.version = "9.9.9"
    mutated.traits = ["BundledWGPU"]
    mutated.staticSwiftStdlib = false
    let resolved = try mutated.resolvingManifest()
    #expect(resolved.version == "9.9.9")
    #expect(resolved.traits == ["BundledWGPU"])
    #expect(!resolved.staticSwiftStdlib)
    #expect(resolved.bundleIdentifier == "com.acme.studio")
  }
}
