import ArgumentParser
import Logging
import SerenaRender
import SerenaTesting
import Subprocess
import Testing

@testable import SerenaCLIKit

#if canImport(System)
  import System
#else
  import SystemPackage
#endif

private struct TestVersionRootCLI: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "serena",
    version: SerenaCLIInfo.version,
    subcommands: [TestVersionSub.self],
    defaultSubcommand: TestVersionSub.self
  )
  @OptionGroup var global: SerenaGlobalOptions
}

private struct TestVersionSub: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "version")
  @OptionGroup var global: SerenaGlobalOptions
}

@Suite("Wave 42A: Bundle.module E2E, DevRunner Session, Scaffolder & Plugin Routing")
struct Phase42RuntimeAndWorkflowTests {
  // MARK: - 1. Real End-to-End SwiftPM .resources Bundle.module Packaging

  #if !os(Windows)
    @Test("Real SwiftPM .copy(Assets/logo.png) Bundle.module loads inside relocated packaged app")
    func realSwiftPMBundleModuleLoadsInPackagedLayout() async throws {
      let root = try Phase42TestSupport.makeTempDir(prefix: "bundle-mod")
      defer { Phase42TestSupport.removeTree(root) }

      let pngBytes = PNGCodec.encode(PackageIconSynthesizer.synthesizeDefaultIcon(size: 16))
      let pkgDir = try Self.stageBundleDemoPackage(in: root, pngBytes: pngBytes)
      let outDir = PackageFileSystem.joinPath(root, "dist")

      #if os(macOS)
        try await Self.verifyMacOSBundleDemo(
          root: root,
          pkgDir: pkgDir,
          outDir: outDir,
          pngByteCount: pngBytes.count
        )
      #elseif os(Linux)
        try await Self.verifyLinuxBundleDemo(
          root: root,
          pkgDir: pkgDir,
          outDir: outDir,
          pngByteCount: pngBytes.count
        )
      #endif
    }
  #endif

  // MARK: - 2. DevRunner Workspace Socket, Fallback, Session File & Traits

  @Test("DevRunner defaults to workspace .serena/dev.sock, falls back >100B, and writes session")
  func devRunnerWorkspaceSocketFallbackAndSession() throws {
    let root = try Phase42TestSupport.makeTempDir(prefix: "dev-sock")
    defer { Phase42TestSupport.removeTree(root) }

    let shortPath = "/tmp/serena-ws"
    let shortSock = DevOptions.defaultInspectorSocketPath(forPackagePath: shortPath)
    #expect(shortSock == "/tmp/serena-ws/.serena/dev.sock")
    #expect(shortSock.utf8.count <= DevOptions.maxUnixSocketPathBytes)

    let longSegment = String(repeating: "nested-workspace-", count: 6)
    let longPath = PackageFileSystem.joinPath(root, longSegment)
    try PackageFileSystem.createDirectory(at: longPath)
    let longSockA = DevOptions.defaultInspectorSocketPath(forPackagePath: longPath)
    let longSockB = DevOptions.defaultInspectorSocketPath(forPackagePath: longPath)
    #expect(longSockA == longSockB)
    #expect(longSockA.utf8.count <= DevOptions.maxUnixSocketPathBytes)
    #if !os(Windows)
      #expect(longSockA.hasPrefix("/tmp/serena-dev-"))
      #expect(longSockA.hasSuffix(".sock"))
    #endif

    let devOpts = try DevOptions.parse([
      "--package-path", shortPath,
      "--traits", "SerenaMetal,BundledSDL3",
      "--disable-default-traits",
      "--dry-run",
    ])
    #expect(devOpts.inspectorSocketPath == "/tmp/serena-ws/.serena/dev.sock")
    #expect(devOpts.traits == ["SerenaMetal", "BundledSDL3"])
    #expect(devOpts.disableDefaultTraits)

    let devPlan = try DevRunner.plan(devOpts)
    #expect(devPlan.contains { $0.contains("--disable-default-traits") })
    #expect(devPlan.contains { $0.contains("--traits SerenaMetal,BundledSDL3") })
    #expect(devPlan.contains { $0.contains("dev-session.json") })

    let meta = DevSessionMetadata(
      socketPath: longSockA,
      product: "DemoApp",
      packagePath: longPath,
      pid: 12_345,
      startedAtUnixSeconds: 1_700_000_000
    )
    let writtenPath = try DevRunner.writeDevSession(meta, inPackagePath: longPath)
    #expect(writtenPath == PackageFileSystem.joinPath(longPath, ".serena/dev-session.json"))
    #expect(PackageFileSystem.isRegularFile(at: writtenPath))

    let loaded = try DevRunner.readDevSession(inPackagePath: longPath)
    #expect(loaded == meta)

    let snap = SourceTreeSnapshot.capture(roots: ["."], baseDirectory: longPath)
    #expect(snap.entries.keys.allSatisfy { !$0.contains("/.serena/") })

    DevRunner.removeDevSession(inPackagePath: longPath)
    #expect(!PackageFileSystem.fileExists(at: writtenPath))
    #expect(try DevRunner.readDevSession(inPackagePath: longPath) == nil)
  }

  // MARK: - 3. SerenaPlugin Global-Flag Routing, serena version & Scaffolder branch: "main"

  @Test("SerenaPluginRouting scans past global --log-level flags before classifying subcommands")
  func serenaPluginRoutingWithGlobalFlags() throws {
    #expect(SerenaPluginRouting.classify(["--log-level", "debug", "dev"]) == .passthroughTopLevel)
    #expect(
      SerenaPluginRouting.classify(["--log-level=trace", "init", "MyApp"]) == .passthroughTopLevel
    )
    #expect(SerenaPluginRouting.classify(["--log-level", "info", "mcp"]) == .passthroughTopLevel)
    #expect(
      SerenaPluginRouting.classify(["--log-level", "debug", "version"]) == .passthroughTopLevel
    )
    #expect(SerenaPluginRouting.classify(["version"]) == .passthroughTopLevel)
    #expect(SerenaPluginRouting.classify(["--version"]) == .passthroughTopLevel)
    #expect(
      SerenaPluginRouting.classify(["--log-level", "debug", "--version"]) == .passthroughTopLevel
    )
    #expect(
      SerenaPluginRouting.classify(["--log-level=debug", "--help"]) == .passthroughTopLevel
    )
    #expect(SerenaPluginRouting.classify(["--log-level", "debug", "-h"]) == .passthroughTopLevel)

    #expect(
      SerenaPluginRouting.classify(["--log-level", "debug", "package", "--format", "app"])
        == .package(arguments: ["--log-level", "debug", "--format", "app"])
    )
    #expect(
      SerenaPluginRouting.classify(["--log-level", "debug", "--version", "1.2.3"])
        == .package(arguments: ["--log-level", "debug", "--version", "1.2.3"])
    )
    #expect(SerenaPluginRouting.classify([]) == .package(arguments: []))
    #expect(
      SerenaPluginRouting.classify(["--log-level=debug", "--traits", "SerenaMetal"])
        == .package(arguments: ["--log-level=debug", "--traits", "SerenaMetal"])
    )

    // Blocker 3: missing or flag-as-value --log-level routes directly to CLI error/help.
    #expect(SerenaPluginRouting.classify(["--log-level"]) == .passthroughTopLevel)
    #expect(SerenaPluginRouting.classify(["--log-level", "--help"]) == .passthroughTopLevel)
    #expect(SerenaPluginRouting.classify(["--log-level", "-h"]) == .passthroughTopLevel)
    #expect(SerenaPluginRouting.classify(["--log-level", "--version"]) == .passthroughTopLevel)
    #expect(
      SerenaPluginRouting.classify(["--log-level=debug", "package", "--manifest", "serena.json"])
        == .package(arguments: ["--log-level=debug", "--manifest", "serena.json"])
    )

    // Blocker 3: direct-build & malformed-flag scanning parity.
    let manifestFlags = SerenaPluginRouting.scanPackageFlags(["--manifest", "serena.json"])
    #expect(manifestFlags.hasManifest)
    #expect(manifestFlags.needsDirectBuild)
    #expect(!manifestFlags.hasMalformedFlag)

    let negFlags = SerenaPluginRouting.scanPackageFlags([
      "--no-static-swift-stdlib", "--no-gui-subsystem", "--no-disable-default-traits",
    ])
    #expect(negFlags.needsDirectBuild)
    #expect(!negFlags.hasUnknownFlag)
    #expect(!negFlags.hasMalformedFlag)

    #expect(SerenaPluginRouting.scanPackageFlags(["--product"]).hasMalformedFlag)
    #expect(
      SerenaPluginRouting.scanPackageFlags(["--product", "--format", "app"]).hasMalformedFlag
    )
    #expect(SerenaPluginRouting.scanPackageFlags(["--output="]).hasMalformedFlag)
    #expect(!SerenaPluginRouting.scanPackageFlags(["--sign", "-"]).hasMalformedFlag)

    #expect(SerenaPluginRouting.manifestRequiresDirectBuild(jsonText: "{\"traits\":[\"A\"]}"))
    #expect(SerenaPluginRouting.manifestRequiresDirectBuild(jsonText: "{\"product\":\"app\"}"))
    #expect(SerenaPluginRouting.manifestRequiresDirectBuild(jsonText: "{invalid json"))
    #expect(
      !SerenaPluginRouting.manifestRequiresDirectBuild(jsonText: "{\"displayName\":\"Demo\"}")
    )

    let parsedVersion = try TestVersionRootCLI.parseAsRoot(["--log-level", "debug", "version"])
    let versionSub = try #require(parsedVersion as? TestVersionSub)
    #expect(try versionSub.global.resolveLogLevel() == .debug)
    #expect(SerenaCLIInfo.version.hasPrefix("serena "))
  }

  @Test("Blocker 6: release.yml avoids run-block expression injection & verifies tags and SHA256")
  func releaseWorkflowHardeningChecks() throws {
    let thisFile = #filePath
    let testsDir = PackageFileSystem.parentDirectory(of: thisFile)
    let repoRoot = PackageFileSystem.parentDirectory(
      of: PackageFileSystem.parentDirectory(of: testsDir)
    )
    let workflowText = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(repoRoot, ".github/workflows/release.yml")
    )
    let templateText = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(repoRoot, "Formula/serena.rb.template")
    )

    #expect(workflowText.contains("cancel-in-progress: false"))
    #expect(workflowText.contains("^v[0-9]+\\.[0-9]+\\.[0-9]+([-.][A-Za-z0-9.]+)?$"))
    #expect(workflowText.contains("sha256sum -c SHA256SUMS.txt"))
    #expect(workflowText.contains("^[0-9a-f]{64}$"))
    #expect(workflowText.contains("grep -q '{{' Formula/serena.rb"))

    // Ensure zero `${{ needs.` or `${{ inputs.` or `${{ matrix.` inside any `run:` block.
    var inRunBlock = false
    var runBlockIndent = 0
    for rawLine in workflowText.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(rawLine)
      let indent = line.prefix { $0 == " " }.count
      let trimmed = line.dropFirst(indent)
      if inRunBlock {
        if !trimmed.isEmpty && indent <= runBlockIndent {
          inRunBlock = false
        } else {
          #expect(!line.contains("${{ needs."))
          #expect(!line.contains("${{ inputs."))
          #expect(!line.contains("${{ matrix."))
        }
      }
      if trimmed.hasPrefix("run:") {
        let afterRun = trimmed.dropFirst("run:".count).drop { $0 == " " }
        if afterRun.hasPrefix("|") || afterRun.hasPrefix(">") {
          inRunBlock = true
          runBlockIndent = indent
        } else {
          #expect(!afterRun.contains("${{ needs."))
          #expect(!afterRun.contains("${{ inputs."))
          #expect(!afterRun.contains("${{ matrix."))
        }
      }
    }

    for placeholder in [
      "{{TAG}}", "{{VERSION}}", "{{MACOS_ARM64_SHA256}}",
      "{{LINUX_X86_64_SHA256}}", "{{LINUX_ARM64_SHA256}}",
    ] {
      #expect(templateText.contains(placeholder))
      #expect(workflowText.contains("s|\(placeholder)|"))
    }
  }

  @Test("ProjectScaffolder defaults to branch: main and ignores .serena/ in .gitignore")
  func scaffolderDefaultsToMainBranch() throws {
    let root = try Phase42TestSupport.makeTempDir(prefix: "scaffold-main")
    defer { Phase42TestSupport.removeTree(root) }

    let projectDir = PackageFileSystem.joinPath(root, "MainApp")
    let opts = try InitOptions.parse(["MainApp", "--output", projectDir])
    #expect(opts.serenaVersion == nil)
    #expect(opts.serenaPath == nil)

    _ = try ProjectScaffolder.scaffold(opts)
    let packageSwift = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(projectDir, "Package.swift")
    )
    #expect(
      packageSwift.contains(
        ".package(url: \"https://github.com/vercel-labs/serena.git\", branch: \"main\")"
      )
    )
    #expect(!packageSwift.contains("from: \"0.2.0\""))

    let gitignore = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(projectDir, ".gitignore")
    )
    #expect(gitignore.contains(".serena/"))
  }
}

extension Phase42RuntimeAndWorkflowTests {
  #if !os(Windows)
    private static func stageBundleDemoPackage(
      in root: String,
      pngBytes: [UInt8]
    ) throws -> String {
      let pkgDir = PackageFileSystem.joinPath(root, "BundleDemo")
      let assetsDir = PackageFileSystem.joinPath(pkgDir, "Sources/BundleDemo/Assets")
      try PackageFileSystem.createDirectory(at: assetsDir)
      try PackageFileSystem.writeBytes(
        pngBytes,
        to: PackageFileSystem.joinPath(assetsDir, "logo.png")
      )

      let manifestSwift = """
        // swift-tools-version: 6.4
        import PackageDescription

        let package = Package(
          name: "BundleDemo",
          platforms: [.macOS("15.0")],
          targets: [
            .executableTarget(
              name: "BundleDemo",
              resources: [.copy("Assets/logo.png")]
            ),
          ]
        )
        """
      try POSIXFileIO.writeUTF8(
        manifestSwift,
        to: PackageFileSystem.joinPath(pkgDir, "Package.swift")
      )

      let serenaManifest = """
        {
          "displayName": "BundleDemoApp",
          "bundleId": "dev.serena.bundledemo",
          "minimumOSVersion": "27.0",
          "desktopCategories": ["Development", "Graphics"],
          "startupWMClass": "dev.serena.bundledemo.wm"
        }
        """
      try POSIXFileIO.writeUTF8(
        serenaManifest,
        to: PackageFileSystem.joinPath(pkgDir, "serena.json")
      )

      let mainSwift = """
        import Foundation
        #if canImport(Darwin)
          import Darwin
        #elseif canImport(Glibc)
          import Glibc
        #elseif canImport(Musl)
          import Musl
        #endif

        guard let url = Bundle.module.url(forResource: "logo", withExtension: "png") else {
          print("MISSING_LOGO")
          exit(2)
        }
        let data = try Data(contentsOf: url)
        let magic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard Array(data.prefix(8)) == magic else {
          print("BAD_PNG_MAGIC")
          exit(3)
        }
        print("BUNDLE_MODULE_OK:\\(data.count):\\(Bundle.module.bundlePath)")
        """
      try POSIXFileIO.writeUTF8(
        mainSwift,
        to: PackageFileSystem.joinPath(pkgDir, "Sources/BundleDemo/main.swift")
      )
      return pkgDir
    }
  #endif

  #if os(macOS)
    private static func verifyMacOSBundleDemo(
      root: String,
      pkgDir: String,
      outDir: String,
      pngByteCount: Int
    ) async throws {
      let appResult = try await AppPackager.package(
        PackageOptions(
          product: "BundleDemo",
          format: .app,
          outputDirectory: outDir,
          packagePath: pkgDir,
          strip: true,
          sign: .adHoc,
          verify: true
        )
      )
      #expect(appResult.artifactPath == PackageFileSystem.joinPath(outDir, "BundleDemoApp.app"))
      #expect(appResult.copiedResourceBundles.contains("BundleDemo_BundleDemo.bundle"))
      #expect(appResult.verified)

      let linuxTar = try await Self.stageLinuxTarballFromMacOSBundle(
        root: root,
        pkgDir: pkgDir,
        outDir: outDir,
        appPath: appResult.artifactPath
      )
      #expect(linuxTar.copiedResourceBundles.contains("BundleDemo_BundleDemo.bundle"))

      // Delete original source + .build tree to prove packaged .app loads from Contents/Resources.
      Phase42TestSupport.removeTree(pkgDir)

      let run = try await Subprocess.run(
        .path(FilePath("\(appResult.artifactPath)/Contents/MacOS/BundleDemo")),
        output: .string(limit: 8_192),
        error: .string(limit: 8_192)
      )
      #expect(run.terminationStatus.isSuccess, "stderr: \(run.standardError)")
      #expect(run.standardOutput.contains("BUNDLE_MODULE_OK:\(pngByteCount):"))
      let expectedBundle = "BundleDemoApp.app/Contents/Resources/BundleDemo_BundleDemo.bundle"
      #expect(run.standardOutput.contains(expectedBundle))

      try await Self.verifyUnpackedLinuxTarball(
        root: root,
        tarballPath: linuxTar.artifactPath,
        pngByteCount: pngByteCount
      )
    }

    private static func stageLinuxTarballFromMacOSBundle(
      root: String,
      pkgDir: String,
      outDir: String,
      appPath: String
    ) async throws -> PackageResult {
      let linuxStage = PackageFileSystem.joinPath(root, "linux-stage")
      try PackageFileSystem.createDirectory(at: linuxStage)
      try PackageFileSystem.copyRegularFileFollowingSymlinks(
        from: PackageFileSystem.joinPath(appPath, "Contents/MacOS/BundleDemo"),
        to: PackageFileSystem.joinPath(linuxStage, "BundleDemo"),
        overwrite: true
      )
      try PackageFileSystem.copyItem(
        from: PackageFileSystem.joinPath(
          appPath,
          "Contents/Resources/BundleDemo_BundleDemo.bundle"
        ),
        to: PackageFileSystem.joinPath(linuxStage, "BundleDemo_BundleDemo.bundle"),
        overwrite: true
      )
      return try await AppPackager.package(
        PackageOptions(
          product: "BundleDemo",
          format: .tarball,
          outputDirectory: outDir,
          packagePath: pkgDir,
          prebuiltBinaryPath: PackageFileSystem.joinPath(linuxStage, "BundleDemo"),
          strip: false,
          verify: true
        )
      )
    }

    private static func verifyUnpackedLinuxTarball(
      root: String,
      tarballPath: String,
      pngByteCount: Int
    ) async throws {
      let extractDir = PackageFileSystem.joinPath(root, "unpacked-linux")
      try PackageFileSystem.createDirectory(at: extractDir)
      let extract = try await Subprocess.run(
        .name("tar"),
        arguments: ["-xzf", tarballPath, "-C", extractDir],
        output: .discarded,
        error: .string(limit: 8_192)
      )
      #expect(extract.terminationStatus.isSuccess)
      let desktopPath = PackageFileSystem.joinPath(
        extractDir,
        "BundleDemoApp.AppDir/dev.serena.bundledemo.desktop"
      )
      let desktopText = try POSIXFileIO.readUTF8(at: desktopPath)
      #expect(desktopText.contains("Categories=Development;Graphics;"))
      #expect(desktopText.contains("StartupWMClass=dev.serena.bundledemo.wm"))

      let nestedLogo = PackageFileSystem.joinPath(
        extractDir,
        "BundleDemoApp.AppDir/usr/bin/BundleDemo_BundleDemo.bundle/Contents/Resources/logo.png"
      )
      let flatLogo = PackageFileSystem.joinPath(
        extractDir,
        "BundleDemoApp.AppDir/usr/bin/BundleDemo_BundleDemo.bundle/logo.png"
      )
      #expect(
        PackageFileSystem.isRegularFile(at: nestedLogo)
          || PackageFileSystem.isRegularFile(at: flatLogo)
      )

      let appRun = try await Subprocess.run(
        .path(FilePath("\(extractDir)/BundleDemoApp.AppDir/AppRun")),
        output: .string(limit: 8_192),
        error: .string(limit: 8_192)
      )
      #expect(appRun.terminationStatus.isSuccess, "stderr: \(appRun.standardError)")
      #expect(appRun.standardOutput.contains("BUNDLE_MODULE_OK:\(pngByteCount):"))
    }
  #elseif os(Linux)
    private static func verifyLinuxBundleDemo(
      root: String,
      pkgDir: String,
      outDir: String,
      pngByteCount: Int
    ) async throws {
      let tarResult = try await AppPackager.package(
        PackageOptions(
          product: "BundleDemo",
          format: .tarball,
          outputDirectory: outDir,
          packagePath: pkgDir,
          strip: true,
          verify: false
        )
      )
      let hasBundle =
        tarResult.copiedResourceBundles.contains("BundleDemo_BundleDemo.resources")
        || tarResult.copiedResourceBundles.contains("BundleDemo_BundleDemo.bundle")
      #expect(hasBundle)

      Phase42TestSupport.removeTree(pkgDir)
      let extractDir = PackageFileSystem.joinPath(root, "unpacked")
      try PackageFileSystem.createDirectory(at: extractDir)
      let extract = try await Subprocess.run(
        .name("tar"),
        arguments: ["-xzf", tarResult.artifactPath, "-C", extractDir],
        output: .discarded,
        error: .string(limit: 8_192)
      )
      #expect(extract.terminationStatus.isSuccess)

      let run = try await Subprocess.run(
        .path(FilePath("\(extractDir)/BundleDemoApp.AppDir/AppRun")),
        output: .string(limit: 8_192),
        error: .string(limit: 8_192)
      )
      #expect(run.terminationStatus.isSuccess, "stderr: \(run.standardError)")
      #expect(run.standardOutput.contains("BUNDLE_MODULE_OK:\(pngByteCount):"))
    }
  #endif
}
