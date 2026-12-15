import SerenaA11y
import SerenaAppTooling
import SerenaCore
import SerenaHostSPI
import SerenaRuntime
import SerenaTesting
import SerenaUI
import Testing

@testable import SerenaCLIKit

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

private struct HeadlessStorageProbeView: View {
  @AppStorage("probeKey") private var probeValue: String = "initial"

  var body: some View {
    VStack {
      Button("Write") {
        $probeValue.wrappedValue = "updated"
      }.id("write-btn")
      Text(probeValue).id("probe-label")
    }
  }
}

@Suite("HeadlessSession Storage & AppPackager serena-metadata.json")
struct PackagerAndHeadlessStorageTests {
  private static func makeTempDir(tag: String) throws -> String {
    let suffix = UInt64.random(in: 100_000...999_999)
    let dir = PackageFileSystem.joinPath(
      POSIXFileIO.temporaryDirectory,
      "serena-p46-tooling-\(tag)-\(suffix)"
    )
    try PackageFileSystem.createDirectory(at: dir)
    return dir
  }

  private static func makeContext(
    format: PackageFormat,
    root: String,
    outDir: String,
    artifactName: String,
    dummyBinary: String,
    manifest: SerenaAppManifest
  ) -> ResolvedPackageContext {
    let options = PackageOptions(
      product: "DemoBin",
      format: format,
      outputDirectory: outDir,
      packagePath: root,
      prebuiltBinaryPath: dummyBinary,
      manifest: manifest,
      bundleIdentifier: "com.acme.demostudio",
      displayName: "Demo Studio",
      version: "2.4.1",
      buildNumber: "41",
      strip: false,
      sign: .none,
      verify: false
    )
    return ResolvedPackageContext(
      options: options,
      productName: "DemoBin",
      displayName: "Demo Studio",
      bundleIdentifier: "com.acme.demostudio",
      artifactPath: PackageFileSystem.joinPath(outDir, artifactName)
    )
  }

  @Test("HeadlessSession isolates @AppStorage with MemoryAppStorageProvider by default")
  @AppActor
  func headlessSessionMemoryAppStorageIsolation() async throws {
    let sessionA = try await HeadlessSession { HeadlessStorageProbeView() }
    let sessionB = try await HeadlessSession { HeadlessStorageProbeView() }

    #expect(sessionA.host.environment.appStorageProvider is MemoryAppStorageProvider)
    #expect(sessionB.host.environment.appStorageProvider is MemoryAppStorageProvider)
    #expect(
      ObjectIdentifier(sessionA.host.environment.appStorageProvider)
        != ObjectIdentifier(sessionB.host.environment.appStorageProvider)
    )

    #expect(try await sessionA.press(id: "write-btn"))
    #expect(sessionA.host.semanticTree.node(forKey: "probe-label")?.label == "updated")
    #expect(sessionB.host.semanticTree.node(forKey: "probe-label")?.label == "initial")

    let injected = MemoryAppStorageProvider()
    try injected.saveRaw(Array("\"seeded\"".utf8), forKey: "probeKey")
    let sessionC = try await HeadlessSession(appStorageProvider: injected) {
      HeadlessStorageProbeView()
    }
    #expect(sessionC.host.semanticTree.node(forKey: "probe-label")?.label == "seeded")
  }

  private static func makeTestManifest() -> SerenaAppManifest {
    SerenaAppManifest(
      name: "DemoBin",
      displayName: "Demo Studio",
      bundleId: "com.acme.demostudio",
      version: "2.4.1",
      build: "41",
      urlSchemes: [URLSchemeEntry(name: "Demo", schemes: ["demostudio", "demo"])]
    )
  }

  private static func makeDummyBinary(in root: String) throws -> String {
    let dummyBinary = PackageFileSystem.joinPath(root, "DemoBin")
    try PackageFileSystem.writeUTF8("#!/bin/sh\necho ok\n", to: dummyBinary)
    try PackageFileSystem.setPermissions(0o755, at: dummyBinary)
    return dummyBinary
  }

  @Test("AppPackager emits serena-metadata.json for Windows portable and macOS .app bundles")
  func appPackagerEmitsWindowsAndMacOSMetadata() async throws {
    let root = try Self.makeTempDir(tag: "packager-win-mac")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let dummyBinary = try Self.makeDummyBinary(in: root)
    let manifest = Self.makeTestManifest()

    let windowsExecutable = PackageFileSystem.joinPath(root, "DemoBin.exe")
    try await PackagingTestSupport.writeWindowsExecutable(at: windowsExecutable)
    let winCtx = Self.makeContext(
      format: .portableWin, root: root, outDir: PackageFileSystem.joinPath(root, "win-out"),
      artifactName: "Demo Studio-windows-arm64", dummyBinary: windowsExecutable, manifest: manifest
    )
    let winResult = try await WindowsPackager.packageWindowsPortable(
      context: winCtx, binaryPath: windowsExecutable, resourceBundles: []
    )
    let winMetaPath = PackageFileSystem.joinPath(
      winResult.artifactPath, AppMetadata.metadataFilename
    )
    #expect(PackageFileSystem.isRegularFile(at: winMetaPath))
    let resolvedWin = AppMetadata.resolveDefault(
      executablePath: PackageFileSystem.joinPath(winResult.artifactPath, "DemoBin.exe"),
      workspacePath: root
    )
    #expect(resolvedWin.identifier == "com.acme.demostudio")
    #expect(resolvedWin.displayName == "Demo Studio")
    #expect(resolvedWin.version == "2.4.1")
    #expect(resolvedWin.build == "41")
    #expect(resolvedWin.urlSchemes == ["demostudio", "demo"])

    let macCtx = Self.makeContext(
      format: .app, root: root, outDir: PackageFileSystem.joinPath(root, "mac-out"),
      artifactName: "Demo Studio.app", dummyBinary: dummyBinary, manifest: manifest
    )
    #if os(macOS)
      _ = try await MacOSPackager.stageMacOSAppLayout(
        appBundlePath: macCtx.artifactPath, context: macCtx,
        binaryPath: dummyBinary, resourceBundles: []
      )
    #else
      let macRes = PackageFileSystem.joinPath(macCtx.artifactPath, "Contents/Resources")
      try PackageFileSystem.createDirectory(
        at: PackageFileSystem.joinPath(macCtx.artifactPath, "Contents/MacOS")
      )
      try PackageResources.writeSerenaMetadata(for: macCtx, toDirectory: macRes)
    #endif
    let resolvedMac = AppMetadata.resolveDefault(
      executablePath: PackageFileSystem.joinPath(macCtx.artifactPath, "Contents/MacOS/DemoBin"),
      workspacePath: root
    )
    #expect(resolvedMac == resolvedWin)
  }

  @Test("AppPackager emits usr/share/<product>/serena-metadata.json inside Linux AppDir tarball")
  func appPackagerEmitsLinuxAppDirMetadata() async throws {
    let root = try Self.makeTempDir(tag: "packager-linux")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let dummyBinary = try Self.makeDummyBinary(in: root)
    let manifest = Self.makeTestManifest()

    let linuxCtx = Self.makeContext(
      format: .tarball, root: root, outDir: PackageFileSystem.joinPath(root, "linux-out"),
      artifactName: "Demo Studio-linux-arm64.tar.gz", dummyBinary: dummyBinary, manifest: manifest
    )
    let linuxResult = try await AppPackager.packageForFormat(
      context: linuxCtx, binaryPath: dummyBinary, resourceBundles: []
    )
    let extractDir = PackageFileSystem.joinPath(root, "linux-extracted")
    try PackageFileSystem.createDirectory(at: extractDir)
    _ = try await PackageCommandRunner.run(
      "tar", arguments: ["-xzf", linuxResult.artifactPath, "-C", extractDir]
    )
    let resolvedLinux = AppMetadata.resolveDefault(
      executablePath: PackageFileSystem.joinPath(extractDir, "Demo Studio.AppDir/usr/bin/DemoBin"),
      workspacePath: root
    )
    #expect(resolvedLinux.identifier == "com.acme.demostudio")
    #expect(resolvedLinux.displayName == "Demo Studio")
    #expect(resolvedLinux.version == "2.4.1")
    #expect(resolvedLinux.build == "41")
    #expect(resolvedLinux.urlSchemes == ["demostudio", "demo"])
  }
}
