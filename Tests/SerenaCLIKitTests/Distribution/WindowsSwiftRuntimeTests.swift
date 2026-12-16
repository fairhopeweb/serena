import Testing

@testable import SerenaCLIKit

@Suite("Windows Swift runtime staging")
struct WindowsSwiftRuntimeTests {
  internal func makeRuntime(_ path: String, files: [String]) throws {
    try PackageFileSystem.createDirectory(at: path)
    for file in files {
      try PackageFileSystem.writeUTF8(path, to: PackageFileSystem.joinPath(path, file))
    }
  }

  @Test func versionedSDKSelectsOneMatchingRuntimeAndOnlyRedistributables() async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-sdk")
    defer { PackagingTestSupport.removeTree(temp) }
    let root = PackageFileSystem.joinPath(temp, "Programs/Swift")
    let sdk = PackageFileSystem.joinPath(
      root, "Platforms/6.4.4/Windows.platform/Developer/SDKs/Windows.sdk"
    )
    try PackageFileSystem.createDirectory(at: sdk)
    let runtime = PackageFileSystem.joinPath(root, "Runtimes/6.4.4/usr/bin")
    let other = PackageFileSystem.joinPath(root, "Runtimes/6.4.2/usr/bin")
    let expected = [
      "BlocksRuntime.dll", "FoundationEssentials.dll", "swiftCore.dll", "swiftCRT.dll",
      "swiftDispatch.dll", "swiftObservation.dll", "swiftSwiftOnoneSupport.dll",
      "swiftSynchronization.dll", "swiftWinSDK.dll", "swift_Concurrency.dll",
      "swift_StringProcessing.dll", "dispatch.dll",
    ]
    let ignored = [
      "Foundation.dll", "_FoundationICU.dll", "FoundationInternationalization.dll", "combase.dll",
      "SDL3.dll", "swiftUnrelated.dll", "user32.dll", "example.dll", "plutil.exe",
    ]
    try makeRuntime(runtime, files: expected + ignored)
    try makeRuntime(other, files: ["swiftCore.dll", "swiftRuntime.dll"])
    let env = ["SDKROOT": sdk + "/", "LOCALAPPDATA": temp, "PATH": other]
    let environment: (String) -> String? = { env[$0] }
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)

    let copied = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, executable: "app.exe", environment: environment, requiresMainLoop: true
    ) { path, _ in
      let imports: [String]
      switch PackageFileSystem.lastPathComponent(of: path) {
      case "app.exe": imports = expected
      case "swiftDispatch.dll": imports = ["dispatch.dll"]
      default: imports = []
      }
      return DynamicDependencyAuditReport(externalDependencies: imports)
    }
    #expect(copied.libraries == expected.sorted())
    #expect(try PackageFileSystem.contentsOfDirectory(at: stage) == expected.sorted())
    let core = PackageFileSystem.joinPath(stage, "swiftCore.dll")
    #expect(try PackageFileSystem.readBytes(at: core) == Array(runtime.utf8))
  }

  @Test func mainLoopRequiresItsInstalledDispatchRuntime() async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-no-tools")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.4/usr/bin")
    try makeRuntime(runtime, files: ["swiftCore.dll", "swiftDispatch.dll"])
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    let missing = PackageError.verificationFailed(
      reason: "Missing Swift runtime DLL dispatch.dll required by swiftDispatch.dll")
    await #expect(throws: missing) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: temp, executable: "app.exe", environment: environment, requiresMainLoop: true
      ) { path, _ in
        DynamicDependencyAuditReport(
          externalDependencies: [path == "app.exe" ? "swiftDispatch.dll" : "dispatch.dll"])
      }
    }
  }

  @Test(arguments: ["dispatch.dll", "swiftDispatch.dll"])
  func verifiesDispatchOnlyThroughTheStagedSwiftOverlay(_ changed: String) async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-imports")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.4/usr/bin")
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    let expected = [
      "swiftCore.dll", "swiftDispatch.dll", "dispatch.dll", "BlocksRuntime.dll", "swiftCRT.dll",
      "swift_Concurrency.dll",
    ]
    try makeRuntime(
      runtime, files: expected + ["Foundation.dll", "_FoundationICU.dll", "swiftExtra.dll"])
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    let exe = PackageFileSystem.joinPath(stage, "app.exe")
    let exeImports =
      "Image has the following dependencies:\r\nSWIFTDISPATCH.DLL\r\nDiSpAtCh.dll\r\n"
      + "swift_Concurrency.dll\r\nKERNEL32.dll\r\n"
    let copied = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, executable: exe, environment: environment
    ) { path, _ async throws(PackageError) in
      #expect(PackageFileSystem.parentDirectory(of: path) == stage)
      let output: String
      switch PackageFileSystem.lastPathComponent(of: path) {
      case "app.exe": output = exeImports
      case "swiftDispatch.dll":
        output =
          "Image has the following dependencies:\r\nSwiftCore.dll\r\nBlocksRuntime.dll\r\n"
          + "DISPATCH.DLL\r\n"
      case "swift_Concurrency.dll":
        output = "Image has the following dependencies:\r\ndispatch.dll\r\n"
      case "dispatch.dll":
        output = "Image has the following dependencies:\r\nswiftCRT.dll\r\n"
      default:
        output = "Image has the following dependencies:\r\nswiftDispatch.dll\r\nKERNEL32.dll\r\n"
      }
      return try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(output)
    }
    #expect(copied.libraries == expected.sorted())
    #expect(try PackageFileSystem.contentsOfDirectory(at: stage) == expected.sorted())
    let report = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
      exeImports, bundledLibraries: copied.libraries
    )
    #expect(report.externalDependencies == ["DiSpAtCh.dll"])
    let verified = try copied.verify(report, executable: exe)
    #expect(verified.isPure)
    #expect(verified.systemDependencies == ["KERNEL32.dll"])
    #expect(
      verified.bundleRelativeDependencies == [
        "SWIFTDISPATCH.DLL", "swift_Concurrency.dll", "DiSpAtCh.dll",
      ])
    #expect(throws: PackageError.auditFailed(violations: ["DiSpAtCh.dll"])) {
      try copied.verify(report, executable: "other.exe")
    }
    try PackageFileSystem.writeUTF8("changed", to: PackageFileSystem.joinPath(stage, changed))
    #expect(
      throws: PackageError.verificationFailed(reason: "Staged Swift runtime mismatch: \(changed)")
    ) {
      try copied.verify(report, executable: exe)
    }
  }

  @Test(arguments: [
    ["dispatch.dll"],
    ["dispatch.dll", "swift_Concurrency.dll"],
    ["swiftDispatch.dll", "dispatch.dll"],
    ["swiftDispatch.dll", "dispatch.dll", "swift_Concurrency.dll"],
  ])
  func rejectsDirectDispatchWithoutAnOverlayEdge(_ imports: [String]) async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-unpaired")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.4/usr/bin")
    try makeRuntime(
      runtime,
      files: [
        "swiftCore.dll", "swiftDispatch.dll", "dispatch.dll", "swift_Concurrency.dll",
      ])
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    await #expect(throws: PackageError.auditFailed(violations: ["dispatch.dll"])) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: temp, executable: "app.exe", environment: environment
      ) { path, _ async throws(PackageError) in
        switch PackageFileSystem.lastPathComponent(of: path) {
        case "app.exe": return DynamicDependencyAuditReport(externalDependencies: imports)
        case "swift_Concurrency.dll":
          return DynamicDependencyAuditReport(externalDependencies: ["dispatch.dll"])
        default: return DynamicDependencyAuditReport(systemDependencies: ["KERNEL32.dll"])
        }
      }
    }
  }

  @Test func rejectsDispatchFromAnotherInstallationOrTheStagingDirectory() async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-installations")
    defer { PackagingTestSupport.removeTree(temp) }
    let root = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes")
    let runtime = PackageFileSystem.joinPath(root, "6.4.4/usr/bin")
    let other = PackageFileSystem.joinPath(root, "6.4.2/usr/bin")
    try makeRuntime(runtime, files: ["swiftCore.dll", "swiftDispatch.dll"])
    try makeRuntime(other, files: ["swiftCore.dll", "dispatch.dll"])
    try makeRuntime(temp, files: ["dispatch.dll"])
    let env = ["PATH": "\(runtime);\(other)", "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    let missing = PackageError.verificationFailed(
      reason: "Missing Swift runtime DLL dispatch.dll required by swiftDispatch.dll")
    await #expect(throws: missing) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: temp, executable: "app.exe", environment: environment
      ) { path, _ async throws(PackageError) in
        let imports = path == "app.exe" ? ["dispatch.dll", "swiftDispatch.dll"] : ["dispatch.dll"]
        return DynamicDependencyAuditReport(externalDependencies: imports)
      }
    }
  }

  @Test func rejectsDispatchAliasesAndQualifiedImportsEvenAlongsideBareDLLs() throws {
    let blocked = [
      "dispatch.dll", "libdispatch.dll", "dispatchExtra.dll", "vendor\\dispatch.dll",
      "vendor/swiftDispatch.dll", "C:swiftDispatch.dll", "vendor\\KERNEL32.dll",
    ]
    let lines = ["KERNEL32.dll", "swiftDispatch.dll"] + blocked
    let report = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
      "Image has the following dependencies:\r\n" + lines.joined(separator: "\r\n"),
      bundledLibraries: [
        "swiftDispatch.dll", "dispatch.dll", "libdispatch.dll", "dispatchExtra.dll",
      ]
    )
    #expect(report.externalDependencies == blocked)
  }

  @Test(arguments: ["swiftExtra.dll", "Foundation.dll", "dispatch.dll", "swiftCRT.dll"])
  func rejectsUnresolvedRuntimeImports(_ dependency: String) async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-unresolved")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.4/usr/bin")
    try makeRuntime(
      runtime, files: ["swiftCore.dll", "swiftExtra.dll", "Foundation.dll", "dispatch.dll"])
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    let error: PackageError =
      dependency == "swiftCRT.dll"
      ? .verificationFailed(
        reason: "Missing Swift runtime DLL swiftCRT.dll required by swiftCore.dll")
      : .auditFailed(violations: ["swiftCore.dll imports \(dependency)"])
    await #expect(throws: error) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: temp, executable: "app.exe", environment: environment
      ) { path, _ async throws(PackageError) in
        let name = path == "app.exe" ? "swiftCore.dll" : dependency
        return try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
          "Import {\r\n  Name: \(name)\r\n}"
        )
      }
    }
  }

  @Test(arguments: ["app.exe", "swiftCore.dll"])
  func verificationRequiresCOFFToolForEveryImage(_ unavailable: String) async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-tools")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.4/usr/bin")
    try makeRuntime(runtime, files: ["swiftCore.dll"])
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    await #expect(throws: PackageError.toolNotFound("llvm-readobj or dumpbin")) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: temp, executable: "app.exe", environment: environment
      ) { path, _ async throws(PackageError) in
        if PackageFileSystem.lastPathComponent(of: path) == unavailable { return nil }
        return try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
          "Import {\r\n  Name: swiftCore.dll\r\n}"
        )
      }
    }
  }

  @Test func inspectsDispatchImportedByTheConcurrencyExecutor() async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-concurrency")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.4/usr/bin")
    try makeRuntime(runtime, files: ["swiftCore.dll", "swift_Concurrency.dll", "dispatch.dll"])
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    await #expect(throws: PackageError.auditFailed(violations: ["dispatch.dll imports other.dll"]))
    {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: temp, executable: "app.exe", environment: environment
      ) { path, _ async throws(PackageError) in
        let dependency: String
        switch PackageFileSystem.lastPathComponent(of: path) {
        case "app.exe": dependency = "swift_Concurrency.dll"
        case "swift_Concurrency.dll": dependency = "dispatch.dll"
        default: dependency = "other.dll"
        }
        return try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
          "Import {\r\n  Name: \(dependency)\r\n}"
        )
      }
    }
  }

  @Test func pathFallbackRequiresAnInstalledRuntimeWithSwiftCore() async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-path")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Program Files/Swift/Runtimes/6.4.4/usr/bin")
    let partial = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.2/usr/bin")
    let foreign = PackageFileSystem.joinPath(temp, "Other/Swift/Runtimes/6.4.4/usr/bin")
    try makeRuntime(runtime, files: ["swiftCore.dll", "dispatch.dll", "unknown.dll"])
    try makeRuntime(partial, files: ["swiftWinSDK.dll"])
    try makeRuntime(foreign, files: ["swiftCore.dll", "swiftObservation.dll"])
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    var env = [
      "LOCALAPPDATA": temp,
      "ProgramFiles": PackageFileSystem.joinPath(temp, "Program Files"),
      "PATH": ";.;Runtimes/6.4.4/usr/bin;\(foreign);\(partial)",
    ]
    let inspect: (String, [String]) async throws(PackageError) -> DynamicDependencyAuditReport? = {
      path, _ in
      DynamicDependencyAuditReport(externalDependencies: path == "app.exe" ? ["swiftCore.dll"] : [])
    }
    await #expect(throws: PackageError.self) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: stage, executable: "app.exe", environment: { env[$0] }, inspect: inspect)
    }
    env["PATH", default: ""] += ";\(runtime)/"
    let copied = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, executable: "app.exe", environment: { env[$0] }, inspect: inspect)
    #expect(copied.libraries == ["swiftCore.dll"])
  }
}
