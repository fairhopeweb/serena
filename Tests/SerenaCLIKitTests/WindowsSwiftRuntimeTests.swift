import Testing

@testable import SerenaCLIKit

@Suite("Windows Swift runtime staging")
struct WindowsSwiftRuntimeTests {
  private func makeRuntime(_ path: String, files: [String]) throws {
    try PackageFileSystem.createDirectory(at: path)
    for file in files {
      try PackageFileSystem.writeUTF8(path, to: PackageFileSystem.joinPath(path, file))
    }
  }

  @Test func versionedSDKSelectsOneMatchingRuntimeAndOnlyRedistributables() async throws {
    let temp = try Phase42TestSupport.makeTempDir(prefix: "windows-sdk")
    defer { Phase42TestSupport.removeTree(temp) }
    let root = PackageFileSystem.joinPath(temp, "Programs/Swift")
    let sdk = PackageFileSystem.joinPath(
      root, "Platforms/6.4.3/Windows.platform/Developer/SDKs/Windows.sdk"
    )
    try PackageFileSystem.createDirectory(at: sdk)
    let runtime = PackageFileSystem.joinPath(root, "Runtimes/6.4.3/usr/bin")
    let other = PackageFileSystem.joinPath(root, "Runtimes/6.4.2/usr/bin")
    let expected = [
      "BlocksRuntime.dll", "FoundationEssentials.dll", "swiftCore.dll", "swiftCRT.dll",
      "swiftDispatch.dll", "swiftObservation.dll", "swiftSwiftOnoneSupport.dll",
      "swiftSynchronization.dll", "swiftWinSDK.dll", "swift_Concurrency.dll",
      "swift_StringProcessing.dll",
    ]
    let ignored = [
      "Foundation.dll", "_FoundationICU.dll", "FoundationInternationalization.dll", "combase.dll",
      "SDL3.dll", "swiftUnrelated.dll", "user32.dll", "example.dll", "plutil.exe",
    ]
    try makeRuntime(runtime, files: expected + ignored)
    try makeRuntime(other, files: ["swiftCore.dll", "swiftRuntime.dll"])
    let env = ["SDKROOT": sdk + "/", "LOCALAPPDATA": temp, "PATH": other]
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)

    let copied = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, verifiedExecutable: nil, environment: { env[$0] }, inspect: { _, _ in nil }
    )
    #expect(copied.sorted() == expected.sorted())
    #expect(try PackageFileSystem.contentsOfDirectory(at: stage) == expected.sorted())
    let core = PackageFileSystem.joinPath(stage, "swiftCore.dll")
    #expect(try PackageFileSystem.readBytes(at: core) == Array(runtime.utf8))
  }

  @Test(arguments: [true, false])
  func followsRuntimeImportsButNeverApprovesDirectDispatch(overlayNeedsDispatch: Bool) async throws
  {
    let temp = try Phase42TestSupport.makeTempDir(prefix: "windows-imports")
    defer { Phase42TestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.3/usr/bin")
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    try makeRuntime(
      runtime,
      files: [
        "swiftCore.dll", "swiftDispatch.dll", "dispatch.dll", "BlocksRuntime.dll", "swiftCRT.dll",
        "Foundation.dll", "_FoundationICU.dll", "swiftExtra.dll",
      ]
    )
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let exeImports =
      "Image has the following dependencies:\r\nSWIFTDISPATCH.DLL\r\ndispatch.dll\r\n"
    let environment: (String) -> String? = { env[$0] }
    let copied = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, verifiedExecutable: "app.exe", environment: environment
    ) { path, _ async throws(PackageError) in
      let output: String
      switch PackageFileSystem.lastPathComponent(of: path) {
      case "app.exe": output = exeImports
      case "swiftDispatch.dll":
        output =
          "Image has the following dependencies:\r\nSwiftCore.dll\r\nBlocksRuntime.dll\r\n"
          + (overlayNeedsDispatch ? "DISPATCH.DLL\r\n" : "")
      case "dispatch.dll":
        output = "Image has the following dependencies:\r\nswiftCRT.dll\r\n"
      default:
        output = "Image has the following dependencies:\r\nswiftDispatch.dll\r\nKERNEL32.dll\r\n"
      }
      return try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(output)
    }
    var expected = ["swiftDispatch.dll", "swiftCore.dll", "BlocksRuntime.dll"]
    if overlayNeedsDispatch { expected += ["dispatch.dll", "swiftCRT.dll"] }
    #expect(copied == expected.sorted())
    let report = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
      exeImports, bundledLibraries: copied
    )
    #expect(report.externalDependencies == ["dispatch.dll"])
    #expect(!report.isPure)
  }

  @Test(arguments: ["swiftExtra.dll", "Foundation.dll", "dispatch.dll", "swiftCRT.dll"])
  func rejectsUnresolvedRuntimeImports(_ dependency: String) async throws {
    let temp = try Phase42TestSupport.makeTempDir(prefix: "windows-unresolved")
    defer { Phase42TestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.3/usr/bin")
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
        into: temp, verifiedExecutable: "app.exe", environment: environment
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
    let temp = try Phase42TestSupport.makeTempDir(prefix: "windows-tools")
    defer { Phase42TestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.3/usr/bin")
    try makeRuntime(runtime, files: ["swiftCore.dll"])
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    await #expect(throws: PackageError.toolNotFound("llvm-readobj or dumpbin")) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: temp, verifiedExecutable: "app.exe", environment: environment
      ) { path, _ async throws(PackageError) in
        if PackageFileSystem.lastPathComponent(of: path) == unavailable { return nil }
        return try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
          "Import {\r\n  Name: swiftCore.dll\r\n}"
        )
      }
    }
  }

  @Test func inspectsDispatchImportedByTheConcurrencyExecutor() async throws {
    let temp = try Phase42TestSupport.makeTempDir(prefix: "windows-concurrency")
    defer { Phase42TestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.3/usr/bin")
    try makeRuntime(runtime, files: ["swiftCore.dll", "swift_Concurrency.dll", "dispatch.dll"])
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    await #expect(throws: PackageError.auditFailed(violations: ["dispatch.dll imports other.dll"]))
    {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: temp, verifiedExecutable: "app.exe", environment: environment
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
    let temp = try Phase42TestSupport.makeTempDir(prefix: "windows-path")
    defer { Phase42TestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Program Files/Swift/Runtimes/6.4.3/usr/bin")
    let partial = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.2/usr/bin")
    let foreign = PackageFileSystem.joinPath(temp, "Other/Swift/Runtimes/6.4.3/usr/bin")
    try makeRuntime(runtime, files: ["swiftCore.dll", "swiftDispatch.dll", "unknown.dll"])
    try makeRuntime(partial, files: ["swiftWinSDK.dll"])
    try makeRuntime(foreign, files: ["swiftCore.dll", "swiftObservation.dll"])
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    var env = [
      "LOCALAPPDATA": temp,
      "ProgramFiles": PackageFileSystem.joinPath(temp, "Program Files"),
      "PATH": ";.;Runtimes/6.4.3/usr/bin;\(foreign);\(partial)",
    ]
    let missing = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, verifiedExecutable: nil, environment: { env[$0] }, inspect: { _, _ in nil }
    )
    #expect(missing.isEmpty)
    env["PATH", default: ""] += ";\(runtime)/"
    let copied = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, verifiedExecutable: nil, environment: { env[$0] }, inspect: { _, _ in nil }
    )
    #expect(copied.sorted() == ["swiftCore.dll", "swiftDispatch.dll"])
  }
}
