import Testing

@testable import SerenaCLIKit

extension PackagingTestSupport {
  static func writeWindowsExecutable(at path: String) async throws {
    #if os(Windows)
      let source = path + ".swift"
      try PackageFileSystem.writeUTF8(
        "import Dispatch\nprint(DispatchTime.now().uptimeNanoseconds)", to: source)
      _ = try await PackageCommandRunner.run("swiftc", arguments: [source, "-o", path])
    #else
      try PackageFileSystem.writeBytes([0x4D, 0x5A, 0x90, 0x00], to: path)
    #endif
  }
}

extension WindowsSwiftRuntimeTests {
  @Test(arguments: [
    "Foundation.dll", "libFoundation.dll", "_FoundationICU.dll",
    "FoundationInternationalization.dll",
  ])
  func rejectsDirectFoundationImports(_ dependency: String) async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-no-foundation")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.4/usr/bin")
    try makeRuntime(runtime, files: ["swiftCore.dll", dependency])
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    await #expect(throws: PackageError.auditFailed(violations: [dependency])) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: temp, executable: "app.exe", environment: environment
      ) { _, _ in
        DynamicDependencyAuditReport(externalDependencies: [dependency])
      }
    }
  }

  @Test(arguments: [true, false])
  func doesNotFallBackFromMissingSDKRuntimeToDifferentInstalledVersion(
    usesMainLoop: Bool
  ) async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-sdk-mismatch")
    defer { PackagingTestSupport.removeTree(temp) }
    let root = PackageFileSystem.joinPath(temp, "Programs/Swift")
    let sdk = PackageFileSystem.joinPath(
      root, "Platforms/6.4.4/Windows.platform/Developer/SDKs/Windows.sdk")
    let other = PackageFileSystem.joinPath(root, "Runtimes/6.4.2/usr/bin")
    try makeRuntime(other, files: ["swiftCore.dll", "swiftDispatch.dll", "dispatch.dll"])
    let env = ["PATH": other, "LOCALAPPDATA": temp, "SDKROOT": sdk]
    let environment: (String) -> String? = { env[$0] }
    let missing = PackageError.verificationFailed(
      reason: "Missing Swift runtime DLL swiftDispatch.dll required by app.exe")
    await #expect(throws: missing) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: temp, executable: "app.exe", environment: environment, requiresMainLoop: usesMainLoop
      ) { path, _ in
        DynamicDependencyAuditReport(
          externalDependencies: path == "app.exe" ? ["swiftDispatch.dll"] : [])
      }
    }
  }

  @Test func dynamicDispatchRequiresPinnedVersion() async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-pinned")
    defer { PackagingTestSupport.removeTree(temp) }
    let path = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.2/usr/bin")
    try makeRuntime(path, files: ["swiftCore.dll", "swiftDispatch.dll", "dispatch.dll"])
    let env = ["PATH": path, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    let missing = PackageError.verificationFailed(
      reason: "Missing Swift runtime DLL swiftDispatch.dll required by app.exe")
    await #expect(throws: missing) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: temp, executable: "app.exe", environment: environment, requiresMainLoop: true
      ) { path, _ in
        DynamicDependencyAuditReport(
          externalDependencies: path == "app.exe" ? ["swiftDispatch.dll"] : [])
      }
    }
  }

  @Test func validatesWindowsMainLoopDispatchDigest() {
    let digest = "F8B39FD71546ECCFCF2CB440940E5EF70B9E37A71B3E8CD73BDFCCAACD9A3B15"
    #expect(WindowsPackager.matchesMainLoopDispatchDigest("SHA256\r\n\(digest)\r\nOK"))
    #expect(!WindowsPackager.matchesMainLoopDispatchDigest("SHA256 \(digest)"))
    #expect(!WindowsPackager.matchesMainLoopDispatchDigest(String(digest.dropFirst())))
    let changed = String(digest.dropLast()) + (digest.last == "0" ? "1" : "0")
    #expect(!WindowsPackager.matchesMainLoopDispatchDigest(changed))
  }

  @Test func validatesImageArchitectureAndDetectsDynamicImports() throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-pe")
    defer { PackagingTestSupport.removeTree(temp) }
    let file = PackageFileSystem.joinPath(temp, "app.exe")
    var bytes = [UInt8](repeating: 0, count: 128)
    bytes[0] = 0x4D
    bytes[1] = 0x5A
    bytes[0x3C] = 64
    bytes[64] = 0x50
    bytes[65] = 0x45
    bytes[68] = 0x64
    bytes[69] = 0x86
    try PackageFileSystem.writeBytes(bytes, to: file)
    let ordinary = try WindowsPackager.windowsImage(at: file, architecture: "x86_64")
    #expect(!WindowsPackager.usesWindowsMainLoop(ordinary))
    #expect(throws: PackageError.self) {
      try WindowsPackager.windowsImage(at: file, architecture: "arm64")
    }
    bytes.append(contentsOf: "_dispatch_get_main_queue_port_4CF\0".utf8)
    bytes.append(contentsOf: "_dispatch_main_queue_callback_4CF\0".utf8)
    try PackageFileSystem.writeBytes(bytes, to: file)
    let desktop = try WindowsPackager.windowsImage(at: file, architecture: "x86_64")
    #expect(WindowsPackager.usesWindowsMainLoop(desktop))
    bytes[0x3F] = 0xFF
    try PackageFileSystem.writeBytes(bytes, to: file)
    #expect(throws: PackageError.self) {
      try WindowsPackager.windowsImage(at: file, architecture: "x86_64")
    }
  }

  @Test func rejectsWindowsFoundationFamilyAliasesAndQualifiedImports() throws {
    let blocked = [
      "Foundation.dll", "libFoundation.dll", "FoundationNetworking.dll", "FoundationXML.dll",
      "FoundationExtra.dll", "Foundation2.dll", "FoundationInternationalization.dll",
      "libFoundationInternationalization.dll", "libFoundationICU.dll", "_FoundationICU.dll",
      "_FoundationICU74.dll", "FoundationEssentials2.dll", "Foundation.1.dll",
      "vendor\\Foundation.dll", "vendor/FoundationEssentials.dll", "C:FoundationEssentials.dll",
    ]
    let lines = ["KERNEL32.dll", "FoundationEssentials.dll", "swiftCore.dll"] + blocked
    let report = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
      "Image has the following dependencies:\r\n" + lines.joined(separator: "\r\n"),
      bundledLibraries: ["FoundationEssentials.dll", "swiftCore.dll"] + blocked
    )
    #expect(report.systemDependencies == ["KERNEL32.dll"])
    #expect(report.bundleRelativeDependencies == ["FoundationEssentials.dll", "swiftCore.dll"])
    #expect(report.externalDependencies == blocked)
    #expect(!DynamicDependencyAudit.isWindowsForbiddenDLL("FoundationEssentials.dll"))
    for name in blocked {
      if !name.contains("\\"), !name.contains("/"), !name.contains(":") {
        #expect(DynamicDependencyAudit.isWindowsForbiddenDLL(name), "\(name)")
      }
    }
  }

  @Test func rejectsPureReportExecutableMismatchAndTamperedCoreDLL() async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-pure-verify")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.4/usr/bin")
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    try makeRuntime(runtime, files: ["swiftCore.dll"])
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    let exe = PackageFileSystem.joinPath(stage, "app.exe")
    let exeImports = "Image has the following dependencies:\r\nswiftCore.dll\r\nKERNEL32.dll\r\n"
    let copied = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, executable: exe, environment: environment
    ) { path, _ async throws(PackageError) in
      let output =
        PackageFileSystem.lastPathComponent(of: path) == "app.exe"
        ? exeImports : "Image has the following dependencies:\r\nKERNEL32.dll\r\n"
      return try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(output)
    }
    let pureReport = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
      exeImports, bundledLibraries: copied.libraries
    )
    #expect(pureReport.isPure)
    #expect(try copied.verify(pureReport, executable: exe).isPure)
    let otherExe = PackageFileSystem.joinPath(stage, "other.exe")
    #expect(
      throws: PackageError.verificationFailed(
        reason: "Staged Swift runtime executable mismatch: \(otherExe)")
    ) {
      try copied.verify(pureReport, executable: otherExe)
    }
    try PackageFileSystem.writeUTF8(
      "tampered", to: PackageFileSystem.joinPath(stage, "swiftCore.dll")
    )
    #expect(
      throws: PackageError.verificationFailed(
        reason: "Staged Swift runtime mismatch: swiftCore.dll")
    ) {
      try copied.verify(pureReport, executable: exe)
    }
  }
}

extension WindowsSwiftRuntimeTests {
  @Test func rejectsPostStagingImportDrift() async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-drift")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.4/usr/bin")
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    try makeRuntime(
      runtime,
      files: [
        "swiftDispatch.dll", "dispatch.dll", "swiftCore.dll",
      ]
    )
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    let exe = PackageFileSystem.joinPath(stage, "app.exe")
    let copied = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, executable: exe, environment: environment
    ) { path, _ async throws(PackageError) in
      switch PackageFileSystem.lastPathComponent(of: path) {
      case "app.exe":
        return DynamicDependencyAuditReport(externalDependencies: [
          "swiftDispatch.dll", "dispatch.dll",
        ])
      case "swiftDispatch.dll":
        return DynamicDependencyAuditReport(externalDependencies: ["dispatch.dll"])
      default:
        return DynamicDependencyAuditReport(systemDependencies: ["KERNEL32.dll"])
      }
    }
    let driftedReports = [
      DynamicDependencyAuditReport(
        systemDependencies: ["KERNEL32.dll"],
        externalDependencies: ["FoundationInternationalization.dll"]
      ),
      DynamicDependencyAuditReport(
        systemDependencies: ["KERNEL32.dll"],
        externalDependencies: ["dispatch.dll"]
      ),
      DynamicDependencyAuditReport(
        systemDependencies: ["KERNEL32.dll"],
        externalDependencies: ["Foundation.dll", "_FoundationICU.dll"]
      ),
    ]
    for drifted in driftedReports {
      #expect(throws: PackageError.auditFailed(violations: drifted.externalDependencies)) {
        try copied.verify(drifted, executable: exe)
      }
    }
  }
}
