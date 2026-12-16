import SerenaCore
import SerenaInspector
import Testing

@testable import SerenaCLIKit

@Suite("serena doctor")
struct DoctorTests {
  @Test("The Swift minimum is compared numerically, including Apple, Linux and future versions")
  func toolchains() {
    for (version, expected) in [
      ("Apple Swift version 6.4 (swiftlang)", false),
      ("Apple Swift version 6.4.3 (swiftlang)", false),
      ("Apple Swift version 6.4.4 (swiftlang)", true),
      ("Swift version 6.4.4 (swift-6.4.4-RELEASE)", true),
      ("Swift version 6.4.10", true),
      ("Swift version 6.5", true),
      ("Swift version 6.10.0", true),
      ("Swift version 7.0", true),
      ("Swift version 6.3.99", false),
      ("Swift version 6.4..4", false),
      ("Swift version 5.10", false),
      ("Swift version ?", false),
    ] {
      let result = Doctor.toolchainCheck(
        #"{"compilerVersion":"\#(version)","target":{"triple":"x86_64-unknown-linux-gnu"}}"#
      )
      #expect((result.status == .pass) == expected)
      if !expected { #expect(result.remedy?.contains("Swift 6.4.4+") == true) }
    }
    #expect(Doctor.toolchainCheck(nil).status == .error)
    #expect(Doctor.toolchainCheck("not a target").status == .error)
    #if os(macOS)
      #expect(Doctor.sdkCheck("27.2\n").status == .pass)
      #expect(Doctor.sdkCheck("26.5").status == .error)
      #expect(Doctor.sdkCheck(nil).status == .error)
    #endif
  }

  @Test("Runtime preferences are not evidence of an initialized display or GPU")
  func runtimeSettings() throws {
    let checks = SerenaConfiguration.withValues([
      "SERENA_GPU_BACKEND": " WebGPU ", "SDL_VIDEO_DRIVER": "dummy",
      "SERENA_WEBGPU_LIB": "/missing/serena-doctor-library",
    ]) { Doctor.runtimeChecks() }
    let backend = try #require(checks.first { $0.id == "backend" })
    #expect(backend.status == .info)
    #expect(backend.message.contains("WebGPU requested"))
    #expect(checks.contains { $0.id == "driver" && $0.message.contains("dummy") })
    #expect(checks.contains { $0.id == "runtime" && $0.message.contains("not tested") })
    #expect(checks.contains { $0.id == "dependencies.SERENA_WEBGPU_LIB" && $0.status == .warning })
    #expect(DoctorReport(checks: checks).ok)
    #expect(Doctor.backendCheck("SOFTWARE").message.contains("SerenaRef"))
    #expect(Doctor.backendCheck("invalid").status == .warning)
    #expect(Doctor.driverCheck("invalid").status == .warning)
    #expect(Doctor.driverCheck("offscreen").status == .warning)
    #if os(macOS)
      #expect(Doctor.driverCheck("dummy").status == .warning)
      #expect(Doctor.driverCheck("cocoa").status == .info)
      #expect(Doctor.backendCheck("metal").status == .info)
    #else
      #expect(Doctor.driverCheck("dummy").status == .info)
      #expect(Doctor.backendCheck("metal").status == .error)
    #endif
    #if os(Linux)
      SerenaConfiguration.withValues(["DISPLAY": ":0"]) {
        #expect(Doctor.driverCheck("wayland").status == .warning)
        #expect(Doctor.driverCheck("wayland,x11").status == .info)
      }
    #endif
  }

  @Test("Relative library overrides are checked from the package, not the CLI directory")
  func relativeOverrides() throws {
    let root = try PackagingTestSupport.makeTempDir(prefix: "doctor-overrides")
    defer { PackagingTestSupport.removeTree(root) }
    try PackageFileSystem.writeUTF8("fixture", to: PackageFileSystem.joinPath(root, "test.lib"))
    let checks = SerenaConfiguration.withValues([
      "SERENA_SDL3_LIB": "./test.lib", "SERENA_ACCESSKIT_LIB": "./absent.lib",
    ]) { Doctor.runtimeChecks(in: root) }
    #expect(checks.contains { $0.id == "dependencies.SERENA_SDL3_LIB" && $0.status == .info })
    #expect(
      checks.contains { $0.id == "dependencies.SERENA_ACCESSKIT_LIB" && $0.status == .warning })
  }

  @Test("Timeout and compiler failure reports do not relay arbitrary manifest output")
  func boundedEvaluation() async throws {
    let root = try PackagingTestSupport.makeTempDir(prefix: "doctor-timeout")
    defer { PackagingTestSupport.removeTree(root) }
    try PackageFileSystem.writeUTF8(
      "// swift-tools-version: 6.4\n#error(\"private-fixture\")\n",
      to: PackageFileSystem.joinPath(root, "Package.swift"))
    let options = PackageOptions(packagePath: root)
    let checks = await Doctor.projectChecks(options, canRunSwift: true, timeout: .milliseconds(1))
    let timeout = try #require(checks.first)
    #expect(timeout.status == .error)
    #expect(timeout.message.contains("Timed out"))
    #expect(timeout.remedy?.contains("swift package dump-package") == true)
    let failure = await Doctor.projectChecks(options, canRunSwift: true)
    let report = DoctorReport(checks: failure)
    #expect(!report.ok)
    #expect(try !report.rendered(json: true).contains("private-fixture"))
  }

  @Test("Missing Package.swift and invalid serena.json are independently actionable in both modes")
  func missingRequirements() async throws {
    let root = try PackagingTestSupport.makeTempDir(prefix: "doctor")
    defer { PackagingTestSupport.removeTree(root) }
    let manifest = PackageFileSystem.joinPath(root, "serena.json")
    try PackageFileSystem.writeUTF8(#"{"unexpectedKey":true}"#, to: manifest)
    let report = await Doctor.run(packagePath: root, manifestPath: nil, format: .hostDefault)
    #expect(!report.ok)
    let text = try report.rendered(json: false)
    #expect(text.contains("unexpectedKey"))
    #expect(text.contains("--package-path"))
    let json = try JSONValue.parse(report.rendered(json: true))
    #expect(json["schemaVersion"]?.intValue == 1)
    #expect(json["ok"]?.boolValue == false)
    let errors = try #require(json["checks"]?.arrayValue).filter {
      $0["status"] == .string("error")
    }
    #expect(errors.contains { $0["id"] == .string("package") })
    #expect(errors.contains { $0["id"] == .string("manifest") })
    #expect(errors.allSatisfy { $0["remedy"]?.stringValue?.isEmpty == false })
  }

  @Test("SwiftPM dump diagnoses missing local packages without resolving dependencies")
  func packageDependencies() async throws {
    let root = PackageFileSystem.makeTemporaryPath(in: ".", prefix: "doctor-relative")
    try PackageFileSystem.createDirectory(at: root)
    defer { PackagingTestSupport.removeTree(root) }
    let manifest = PackageFileSystem.joinPath(root, "Package.swift")
    try PackageFileSystem.writeUTF8(
      """
      // swift-tools-version: 6.4
      import PackageDescription
      let package = Package(
        name: "Demo", dependencies: [.package(path: "../missing-doctor-package")],
        targets: [.executableTarget(name: "Demo")]
      )
      """, to: manifest)
    // Both probes must invoke Swift from the package, where Swiftly selects .swift-version.
    let dump = await DoctorProbe.run(
      "swift", ["package", "dump-package"], in: root, timeout: .seconds(30))
    let package = try JSONValue.parse(#require(dump.output))
    #expect(package["name"]?.stringValue == "Demo")
    let checks = await Doctor.projectChecks(
      PackageOptions(product: "Demo", packagePath: root), canRunSwift: true
    )
    #expect(checks.contains { $0.id == "package" && $0.status == .pass })
    let missing = try #require(checks.first { $0.id == "dependencies" })
    #expect(missing.status == .error)
    #expect(missing.message.contains("missing-doctor-package"))
    #expect(!PackageFileSystem.fileExists(at: PackageFileSystem.joinPath(root, "Package.resolved")))
    #expect(Doctor.productCheck("Other", executables: ["Demo"]).status == .error)
    #expect(Doctor.productCheck(nil, executables: ["Demo", "Other"]).status == .warning)
    #expect(Doctor.productCheck(nil, executables: []).status == .error)
  }

  #if os(macOS)
    @Test("macOS packaging checks resolve each input against the explicit manifest directory")
    func macOSInputs() throws {
      let root = try PackagingTestSupport.makeTempDir(prefix: "doctor-assets")
      defer { PackagingTestSupport.removeTree(root) }
      let manifest = PackageFileSystem.joinPath(root, "app.json")
      try PackageFileSystem.writeUTF8(
        """
        {"infoPlistMerge":"Extra.plist","masProfile":"App.profile",
         "entitlements":"App.entitlements","assetCatalog":"Assets.xcassets"}
        """, to: manifest)
      var options = try PackageOptions(format: .app, manifestPath: manifest).resolvingManifest()
      let missing = Doctor.assetChecks(options)
      #expect(missing.allSatisfy { $0.status == .error && $0.remedy != nil })
      #expect(
        Set(missing.map(\.id)) == [
          "packaging.infoPlistMerge", "packaging.masProfile", "packaging.entitlements",
          "packaging.assetCatalog",
        ])
      options.format = .singleBinary
      #expect(Doctor.assetChecks(options).map(\.id) == ["packaging.entitlements"])
      options.format = .app
      for name in ["Extra.plist", "App.profile", "App.entitlements"] {
        try PackageFileSystem.writeUTF8("fixture", to: PackageFileSystem.joinPath(root, name))
      }
      try PackageFileSystem.createDirectory(at: PackageFileSystem.joinPath(root, "Assets.xcassets"))
      #expect(!DoctorReport(checks: Doctor.assetChecks(options)).ok)
      try PackageFileSystem.writeUTF8(
        "<plist><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>",
        to: PackageFileSystem.joinPath(root, "App.entitlements"))
      #expect(Doctor.assetChecks(options).isEmpty)
      options.entitlementsPath = nil
      for format in [PackageFormat.app, .dmg, .pkg] {
        options.format = format
        let checks = Doctor.assetChecks(options)
        #expect(!DoctorReport(checks: checks).ok)
        #expect(checks.first?.status == .error)
        #expect(checks.first?.remedy?.contains("com.apple.security.app-sandbox") == true)
      }
      options.format = .singleBinary
      #expect(Doctor.assetChecks(options).isEmpty)
    }
  #endif

  @Test("Packaging checks only tools and assets used by the chosen format")
  func packaging() async throws {
    let incompatible = try #require(
      PackageFormat.allCases.first { !Doctor.supportedFormats.contains($0) }
    )
    let checks = await Doctor.packagingChecks(PackageOptions(format: incompatible))
    #expect(checks.first?.status == .error)
    #expect(checks.first?.remedy?.contains(PackageFormat.hostDefault.rawValue) == true)
    let missing = await Doctor.packagingChecks(PackageOptions(iconPath: "missing-doctor-icon.png"))
    #expect(missing.contains { $0.id == "packaging.icon" && $0.status == .error })
    let tools = Doctor.requiredTools(PackageOptions())
    #if os(macOS)
      #expect(tools.contains("codesign"))
      #expect(!tools.contains("hdiutil"))
      #expect(Doctor.requiredTools(PackageOptions(format: .dmg)).contains("hdiutil"))
    #elseif os(Linux)
      #expect(tools.contains("readelf") && tools.contains("nm"))
      #expect(!Doctor.requiredTools(PackageOptions(staticSwiftStdlib: true)).contains("readelf"))
      #expect(Doctor.requiredTools(PackageOptions(format: .appImage)).contains("appimagetool"))
    #else
      #expect(!tools.contains("strip"))
    #endif
  }

  @Test("Windows runtime staging requires a COFF tool for both verification settings")
  func windowsCOFFAudit() async throws {
    let combinations: [(Set<String>, DoctorCheck.Status, [String], String)] = [
      ([], .error, ["llvm-readobj", "dumpbin"], "llvm-readobj or dumpbin"),
      (["llvm-readobj"], .pass, ["llvm-readobj"], "llvm-readobj"),
      (["dumpbin"], .pass, ["llvm-readobj", "dumpbin"], "dumpbin"),
      (["llvm-readobj", "dumpbin"], .pass, ["llvm-readobj"], "llvm-readobj"),
    ]
    for format in [PackageFormat.portableWin, .installerWin, .msix] {
      let verified = PackageOptions(format: format, verify: true)
      #expect(Doctor.windowsRuntimeTools(verified) == ["certutil.exe"])
      for (tools, status, expectedProbes, match) in combinations {
        var probed: [String] = []
        let check = try #require(
          await Doctor.windowsCOFFAuditCheck(verified) { tool in
            probed.append(tool)
            return tools.contains(tool)
          }
        )
        #expect(check.id == "packaging.coff" && check.status == status)
        #expect(probed == expectedProbes && check.message.contains(match))
        #expect(DoctorReport(checks: [check]).ok == (status == .pass))
        if status == .error {
          #expect(check.message.contains(format.rawValue))
          #expect(check.remedy?.contains("llvm-readobj") == true)
          #expect(check.remedy?.contains("dumpbin") == true)
        } else {
          #expect(check.remedy == nil)
        }
      }
      let unverified = PackageOptions(format: format, verify: false)
      #expect(Doctor.windowsRuntimeTools(unverified) == ["certutil.exe"])
      let check = await Doctor.windowsCOFFAuditCheck(unverified) { _ in false }
      #expect(check?.status == .error)
    }
    for verify in [true, false] {
      var singleProbed = false
      let single = PackageOptions(format: .singleBinary, verify: verify)
      #expect(Doctor.windowsRuntimeTools(single).isEmpty)
      #expect(
        await Doctor.windowsCOFFAuditCheck(single) { _ in
          singleProbed = true
          return false
        } == nil)
      #expect(!singleProbed)
    }
  }
}
