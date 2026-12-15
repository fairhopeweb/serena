import Testing

@testable import SerenaCLIKit

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("macOS release packaging")
struct MacOSPackagerTests {
  @Test("Manifest resolves artifact sources relative to the manifest and preserves nested values")
  func manifest() throws {
    let input = """
      {
        "embeddedFrameworks":["vendor/Feed.framework"],
        "stagedResources":[{"source":"runtime","destination":"assets/runtime"}],
        "helperBinaries":[
          {"source":"node","destination":"bin/node",
           "preserveUpstreamSignature":{"expectedTeamID":"HX7739G8FX"}},
          {"source":"runner","destination":"bin/runner","entitlements":"runner.plist"}
        ],
        "sparkle":{"feedURL":"https://acme.test/feed","publicEDKey":"abc",
          "enableAutomaticChecks":true,"automaticallyUpdate":false},
        "infoPlistEntries":{
          "CFBundleExecutable":"override","Commit":"abc&def",
          "NSAppTransportSecurity":{"NSAllowsLocalNetworking":true},
          "Extra":[1,2.5,"x"]
        },
        "dmgLayout":{"backgroundImage":"Seed.png","iconSize":96,
          "windowBounds":[120,120,600,360],
          "applicationPosition":[160,180],"applicationsPosition":[440,180]}
      }
      """
    let manifest = try SerenaAppManifest.parse(input)
    let encoded = try JSONEncoder().encode(manifest)
    #expect(try SerenaAppManifest.parse(String(decoding: encoded, as: UTF8.self)) == manifest)
    let options = try PackageOptions().applying(manifest: manifest, baseDirectory: "dir")
    let resolved = try #require(options.manifest)
    #expect(
      resolved.embeddedFrameworks == [PackageFileSystem.joinPath("dir", "vendor/Feed.framework")])
    #expect(resolved.stagedResources?.first?.source == PackageFileSystem.joinPath("dir", "runtime"))
    #expect(resolved.dmgLayout?.backgroundImage == PackageFileSystem.joinPath("dir", "Seed.png"))
    #expect(resolved.helperBinaries?.first?.destination == "bin/node")
    #expect(
      resolved.helperBinaries?.first?.signing
        == .preserveUpstreamSignature(
          expectedTeamID: "HX7739G8FX"))
    #expect(
      resolved.helperBinaries?.last?.signing
        == .signWithEntitlements(
          PackageFileSystem.joinPath("dir", "runner.plist")))
    let plist = PackageArtifacts.renderInfoPlist(
      executable: "Demo", bundleIdentifier: "org.example.demo", displayName: "Demo",
      version: "1.0", buildNumber: "1", manifest: resolved)
    let values = try XMLPlistParser.parseRootDictionary(plist, field: "Info.plist")
    #expect(values["SUEnableAutomaticChecks"] == .bool(true))
    #expect(values["SUAutomaticallyUpdate"] == .bool(false))
    #expect(values["CFBundleExecutable"] == .string("Demo"))
    #expect(values["Commit"] == .string("abc&def"))
    #expect(values["NSAppTransportSecurity"] == .dict(["NSAllowsLocalNetworking": .bool(true)]))
    #expect(values["Extra"] == .array([.integer("1"), .real("2.5"), .string("x")]))
  }

  @Test(
    "Unsafe or ambiguous artifact declarations fail before staging",
    arguments: [
      #"{"embeddedFrameworks":["Foo.dylib"]}"#,
      #"{"embeddedFrameworks":["Foo.framework","x/foo.framework"]}"#,
      #"{"helperBinaries":[{"source":"x","destination":"a"}]}"#,
      #"{"helperBinaries":[{"source":"x","destination":"a","entitlements":"x","bad":1}]}"#,
      #"{"stagedResources":[{"source":"x","destination":"../outside"}]}"#,
      #"{"stagedResources":[{"source":"x","destination":"/outside"}]}"#,
      #"{"stagedResources":[{"source":"x","destination":"a\\b"}]}"#,
      #"{"stagedResources":[{"source":"x","destination":"a"},{"source":"y","destination":"A/b"}]}"#,
      #"{"infoPlistEntries":{"Nested":[null]}}"#,
      #"{"dmgLayout":{"iconSize":42,"magic":true}}"#,
      """
      {"dmgLayout":{"iconSize":42,"applicationPosition":[],"applicationsPosition":[1,2],
        "windowBounds":[1,2,3,4]}}
      """,
      """
      {"helperBinaries":[{"source":"x","destination":"a","entitlements":"x",
        "preserveUpstreamSignature":{"expectedTeamID":"HX7739G8FX"}}]}
      """,
      """
      {"helperBinaries":[{"source":"x","destination":"a",
        "preserveUpstreamSignature":{"expectedTeamID":"not-a-team"}}]}
      """,
    ])
  func invalidManifest(input: String) {
    #expect(throws: PackageError.self) { try SerenaAppManifest.parse(input) }
  }

  @Test("Staging cannot overwrite an input or follow an existing directory link")
  func staging() async throws {
    let root = try PackagingTestSupport.makeTempDir(prefix: "artifacts")
    defer { PackagingTestSupport.removeTree(root) }
    let resources = "\(root)/Demo.app/Contents/Resources"
    try PackageFileSystem.createDirectory(at: resources)
    try PackageFileSystem.writeUTF8("source", to: "\(resources)/input")
    let source = StagedResource(source: "\(resources)/input", destination: "folder/item")
    let manifest = SerenaAppManifest(stagedResources: [source])
    let options = PackageOptions(manifest: manifest)
    let context = ResolvedPackageContext(
      options: options, productName: "Demo", displayName: "Demo", bundleIdentifier: "org.demo",
      artifactPath: "\(root)/Demo.app")
    #expect(throws: PackageError.self) {
      try context.clearStagingDirectory(
        at: context.artifactPath, binaryPath: "\(root)/main", resourceBundles: [])
    }
    #expect(PackageFileSystem.isRegularFile(at: source.source))
    #if !os(Windows)
      try PackageFileSystem.createSymbolicLink(at: "\(resources)/folder", destination: root)
      await #expect(throws: PackageError.self) {
        try await MacOSArtifacts.stage(manifest: manifest, resources: resources, frameworks: root)
      }
      #expect(!PackageFileSystem.fileExists(at: "\(root)/item"))
    #endif
  }

  @Test("Compiled icon name survives an empty actool partial plist")
  func compiledIcon() throws {
    let root = try PackagingTestSupport.makeTempDir(prefix: "empty-actool")
    defer { PackagingTestSupport.removeTree(root) }
    let path = "\(root)/Info.plist"
    let info = PackageArtifacts.renderInfoPlist(
      executable: "Demo", bundleIdentifier: "org.example.demo", displayName: "Demo",
      version: "1.0", buildNumber: "1")
    try PackageFileSystem.writeUTF8(info, to: path)
    try MacOSPackager.mergeActoolPartialPlist(
      at: "\(root)/partial.plist", intoInfoPlistAt: path, compiledAppIcon: true)
    let output = String(decoding: try PackageFileSystem.readBytes(at: path), as: UTF8.self)
    let values = try XMLPlistParser.parseRootDictionary(output, field: "Info.plist")
    #expect(values["CFBundleIconName"] == .string("AppIcon"))
    #expect(values["CFBundleExecutable"] == .string("Demo"))
  }

  #if os(macOS)
    @Test("Absolute install names on a non-native slice are rewritten to the embedded framework")
    func universalFrameworkInstallNames() async throws {
      let root = try PackagingTestSupport.makeTempDir(prefix: "framework-slices")
      defer { PackagingTestSupport.removeTree(root) }
      let framework = "\(root)/Probe.framework"
      try PackageFileSystem.createDirectory(at: framework)
      try PackageFileSystem.writeUTF8("int probe(void) { return 0; }", to: "\(root)/probe.c")
      try PackageFileSystem.writeUTF8(
        "extern int probe(void); int main(void) { return probe(); }", to: "\(root)/main.c")
      #if arch(arm64)
        let native = "arm64"
      #else
        let native = "x86_64"
      #endif
      for arch in ["arm64", "x86_64"] {
        let installRoot = arch == native ? "@rpath" : "/Build"
        _ = try await PackageCommandRunner.run(
          "clang",
          arguments: [
            "-arch", arch, "-dynamiclib", "\(root)/probe.c", "-o", "\(root)/\(arch).dylib",
            "-install_name", "\(installRoot)/Probe.framework/Probe",
          ])
        _ = try await PackageCommandRunner.run(
          "clang",
          arguments: [
            "-arch", arch, "\(root)/main.c", "\(root)/\(arch).dylib", "-o", "\(root)/\(arch)",
            "-Wl,-headerpad_max_install_names",
          ])
      }
      _ = try await PackageCommandRunner.run(
        "lipo",
        arguments: [
          "-create", "\(root)/arm64.dylib", "\(root)/x86_64.dylib", "-output", "\(framework)/Probe",
        ])
      _ = try await PackageCommandRunner.run(
        "lipo",
        arguments: [
          "-create", "\(root)/arm64", "\(root)/x86_64", "-output", "\(root)/App",
        ])
      let result = try await AppPackager.package(
        PackageOptions(
          product: "App", format: .app, outputDirectory: "\(root)/out",
          prebuiltBinaryPath: "\(root)/App",
          manifest: SerenaAppManifest(embeddedFrameworks: [framework]),
          strip: false, universal: true, sign: .none))
      #expect(result.verified)
      let output = try await PackageCommandRunner.run(
        "otool",
        arguments: ["-arch", "all", "-hv", "-l", "\(result.artifactPath)/Contents/MacOS/App"])
      let slices = MacOSDynamicDependencyAudit.parseOtoolLoadOutput(output.stdout)
      #expect(slices.count == 2)
      for slice in slices {
        #expect(slice.required.contains("@rpath/Probe.framework/Probe"))
        #expect(!slice.required.contains("/Build/Probe.framework/Probe"))
      }
    }

    @Test("Postorder signing visits nested apps, XPCs and helper executables exactly once")
    func frameworkOrder() async throws {
      let root = try PackagingTestSupport.makeTempDir(prefix: "nested")
      defer { PackagingTestSupport.removeTree(root) }
      let framework = "\(root)/Update.framework"
      let folder = "\(framework)/Versions/A"
      let app = "\(folder)/Updater.app"
      let service = "\(app)/Contents/XPCServices/Checker.xpc"
      let executable = "\(service)/Contents/MacOS/Checker"
      let output = "\(root)/output"
      try PackageFileSystem.createDirectory(at: "\(service)/Contents/MacOS")
      try PackageFileSystem.createDirectory(at: output)
      try PackageFileSystem.createSymbolicLink(
        at: "\(framework)/Versions/Current", destination: "A")
      try PackageFileSystem.createSymbolicLink(
        at: "\(framework)/Update", destination: "Versions/Current/Update")
      try PackageFileSystem.writeUTF8("int main(void) { return 0; }", to: "\(root)/main.c")
      _ = try await PackageCommandRunner.run(
        "clang", arguments: ["\(root)/main.c", "-o", executable])
      _ = try await PackageCommandRunner.run(
        "clang", arguments: ["-dynamiclib", "\(root)/main.c", "-o", "\(folder)/Update"])
      try PackageFileSystem.copyItem(from: executable, to: "\(folder)/Autoupdate")
      let manifest = SerenaAppManifest(embeddedFrameworks: [framework])
      let staged = try await MacOSArtifacts.stage(
        manifest: manifest, resources: root, frameworks: output)
      #expect(staged.libraries.count == 1 && staged.executables.count == 2)
      let order = staged.nestedCode.map(PackageFileSystem.lastPathComponent(of:))
      #expect(
        order == [
          "Autoupdate", "Update", "Checker", "Checker.xpc", "Updater.app", "Update.framework",
        ])
      try PackageFileSystem.createSymbolicLink(
        at: "\(folder)/outside", destination: "\(root)/main.c")
      try PackageFileSystem.removeItemIfExists(at: "\(output)/Update.framework")
      await #expect(throws: PackageError.self) {
        try await MacOSArtifacts.stage(manifest: manifest, resources: root, frameworks: output)
      }
    }
  #endif

  private struct Icons: Decodable {
    let iconSize: Double
    let backgroundType: Int
    let backgroundImageAlias: Data?
    let arrangeBy: String
  }

  private struct Window: Decodable {
    let windowBounds: String
    let toolbar: Bool
    private enum CodingKeys: String, CodingKey {
      case windowBounds = "WindowBounds"
      case toolbar = "ShowToolbar"
    }
  }

  @Test("Read the allocator, B-tree leaf, icon positions and binary plists independently")
  func finderLayout() throws {
    let layout = DMGLayout(
      windowBounds: [20, 40, 600, 360], applicationPosition: [120, 144],
      applicationsPosition: [410, 144], iconSize: 88)
    let bytes = try FinderLayout.encode(
      layout: layout, application: "Bêta.app", backgroundAlias: [1, 2, 3])
    func number(_ data: ArraySlice<UInt8>) -> Int {
      data.reduce(0) { $0 * 256 + Int($1) }
    }
    var cursor = 0
    func read(_ count: Int) throws -> ArraySlice<UInt8> {
      try #require(count <= bytes.count - cursor)
      defer { cursor += count }
      return bytes[cursor..<(cursor + count)]
    }
    #expect(try number(read(4)) == 1)
    #expect(try String(decoding: read(4), as: UTF8.self) == "Bud1")
    cursor = try number(read(4)) + 4
    #expect(try number(read(4)) == 3)
    cursor += 8
    let superblock = try (number(read(4)) & ~31) + 4
    let leaf = try (number(read(4)) & ~31) + 4
    cursor = superblock
    #expect(try number(read(4)) == 2)
    cursor = leaf
    #expect(try number(read(4)) == 0)
    #expect(try number(read(4)) == 6)
    var positions: [String: [Int]] = [:]
    var records: [String: Data] = [:]
    for _ in 0..<6 {
      let length = try number(read(4))
      let units = try (0..<length).map { _ in UInt16(try number(read(2))) }
      let name = String(decoding: units, as: UTF16.self)
      let key = try String(decoding: read(4), as: UTF8.self)
      let type = try String(decoding: read(4), as: UTF8.self)
      let size = type == "blob" ? try number(read(4)) : 4
      let data = try read(size)
      if key == "Iloc" {
        positions[name] = [number(data.prefix(4)), number(data.dropFirst(4).prefix(4))]
      } else {
        records[key] = Data(data)
      }
    }
    #expect(positions == ["Bêta.app": [120, 144], "Applications": [410, 144]])
    #expect(records["icvl"] == Data("icnv".utf8))
    let decoder = PropertyListDecoder()
    let window = try decoder.decode(Window.self, from: #require(records["bwsp"]))
    #expect(window.windowBounds == "{{20, 40}, {600, 360}}" && !window.toolbar)
    let icons = try decoder.decode(Icons.self, from: #require(records["icvp"]))
    #expect(icons.iconSize == 88 && icons.arrangeBy == "none")
    #expect(icons.backgroundType == 2 && icons.backgroundImageAlias == Data([1, 2, 3]))
  }

  @Test("Load commands keep platform-specific SDK versions separate by slice")
  func sdkStamps() {
    let output = """
      MH_MAGIC_64 ARM64 ALL 0x00 EXECUTE 10 500 PIE
      cmd LC_BUILD_VERSION
      platform MACOS
      minos 26.0
      sdk 27.2
      MH_MAGIC_64 X86_64 ALL 0x00 EXECUTE 10 500 PIE
      cmd LC_BUILD_VERSION
      platform IOS
      minos 15.0
      sdk 19.1
      """
    let slices = MacOSDynamicDependencyAudit.parseOtoolLoadOutput(output)
    #expect(slices.map(\.macOSSDK) == ["27.2", nil])
    #expect(slices.map(\.macOSMinimum) == ["26.0", nil])
  }
}
