import Testing

@testable import SerenaCLIKit

extension WindowsSwiftRuntimeTests {
  @Test(arguments: [
    "Foundation.dll", "FoundationInternationalization.dll", "_FoundationICU.dll",
    "swiftDispatch.dll", "dispatch.dll", "swiftCore.dll", "FoundationEssentials.dll",
  ])
  func verifiesFoundationClosureAndRejectsTampering(_ tampered: String) async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-foundation")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.3/usr/bin")
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    let expected = [
      "BlocksRuntime.dll", "Foundation.dll", "FoundationEssentials.dll",
      "FoundationInternationalization.dll", "_FoundationICU.dll", "dispatch.dll",
      "swiftCRT.dll", "swiftCore.dll", "swiftDispatch.dll",
    ]
    try makeRuntime(runtime, files: expected + ["swiftExtra.dll"])
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    let exe = PackageFileSystem.joinPath(stage, "app.exe")
    let exeImports =
      "Image has the following dependencies:\r\nFOUNDATION.DLL\r\n"
      + "FoundationInternationalization.dll\r\nswiftDispatch.dll\r\ndispatch.dll\r\n"
      + "KERNEL32.dll\r\n"
    let copied = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, verifiedExecutable: exe, environment: environment
    ) { path, _ async throws(PackageError) in
      let output: String
      switch PackageFileSystem.lastPathComponent(of: path) {
      case "app.exe": output = exeImports
      case "Foundation.dll":
        output =
          "Image has the following dependencies:\r\nFoundationInternationalization.dll\r\n"
          + "FoundationEssentials.dll\r\n_FoundationICU.dll\r\nswiftDispatch.dll\r\n"
          + "dispatch.dll\r\nswiftCore.dll\r\n"
      case "FoundationInternationalization.dll":
        output =
          "Image has the following dependencies:\r\n_FoundationICU.dll\r\n"
          + "FoundationEssentials.dll\r\nswiftCore.dll\r\n"
      case "swiftDispatch.dll":
        output =
          "Image has the following dependencies:\r\nswiftCore.dll\r\nBlocksRuntime.dll\r\n"
          + "dispatch.dll\r\n"
      case "dispatch.dll":
        output = "Image has the following dependencies:\r\nswiftCRT.dll\r\n"
      default:
        output = "Image has the following dependencies:\r\nKERNEL32.dll\r\n"
      }
      return try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(output)
    }
    #expect(copied.libraries == expected.sorted())
    let rawReport = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
      exeImports, bundledLibraries: copied.libraries
    )
    #expect(
      rawReport.externalDependencies == [
        "FOUNDATION.DLL", "FoundationInternationalization.dll", "dispatch.dll",
      ]
    )
    let verified = try copied.verify(rawReport, executable: exe)
    #expect(verified.isPure)
    #expect(verified.systemDependencies == ["KERNEL32.dll"])
    #expect(throws: PackageError.auditFailed(violations: rawReport.externalDependencies)) {
      try copied.verify(rawReport, executable: "other.exe")
    }
    try PackageFileSystem.writeUTF8("tampered", to: PackageFileSystem.joinPath(stage, tampered))
    #expect(
      throws: PackageError.verificationFailed(reason: "Staged Swift runtime mismatch: \(tampered)")
    ) {
      try copied.verify(rawReport, executable: exe)
    }
  }

  @Test func verifiesDirectDispatchPairedWithFoundationWithoutSwiftDispatch() async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-foundation-dispatch")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.3/usr/bin")
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    let files = [
      "Foundation.dll", "FoundationInternationalization.dll", "_FoundationICU.dll",
      "dispatch.dll", "swiftCore.dll",
    ]
    try makeRuntime(runtime, files: files)
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    let exe = PackageFileSystem.joinPath(stage, "app.exe")
    let exeImports =
      "Image has the following dependencies:\r\nFoundation.dll\r\ndispatch.dll\r\nKERNEL32.dll\r\n"
    let copied = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, verifiedExecutable: exe, environment: environment
    ) { path, _ async throws(PackageError) in
      let output: String
      switch PackageFileSystem.lastPathComponent(of: path) {
      case "app.exe": output = exeImports
      case "Foundation.dll":
        output =
          "Image has the following dependencies:\r\nFoundationInternationalization.dll\r\n"
          + "dispatch.dll\r\nswiftCore.dll\r\n"
      case "FoundationInternationalization.dll":
        output = "Image has the following dependencies:\r\n_FoundationICU.dll\r\n"
      default:
        output = "Image has the following dependencies:\r\nKERNEL32.dll\r\n"
      }
      return try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(output)
    }
    let rawReport = try DynamicDependencyAudit.parseWindowsCOFFImportsOutput(
      exeImports, bundledLibraries: copied.libraries
    )
    let verified = try copied.verify(rawReport, executable: exe)
    #expect(verified.isPure)
    try PackageFileSystem.removeItemIfExists(
      at: PackageFileSystem.joinPath(stage, "_FoundationICU.dll")
    )
    #expect(
      throws: PackageError.verificationFailed(
        reason: "Staged Swift runtime mismatch: _FoundationICU.dll")
    ) {
      try copied.verify(rawReport, executable: exe)
    }
  }

  @Test(arguments: [
    (["_FoundationICU.dll"], "_FoundationICU.dll"),
    (["Foundation.dll", "_FoundationICU.dll"], "_FoundationICU.dll"),
    (["FoundationInternationalization.dll"], "FoundationInternationalization.dll"),
    (["Foundation.dll", "dispatch.dll"], "dispatch.dll"),
  ])
  func rejectsInvalidDirectFoundationRuntimeEdges(
    imports: [String], violation: String
  ) async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-foundation-bad-direct")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.3/usr/bin")
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    try makeRuntime(
      runtime,
      files: [
        "swiftCore.dll", "Foundation.dll", "FoundationInternationalization.dll",
        "_FoundationICU.dll", "dispatch.dll",
      ]
    )
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    await #expect(throws: PackageError.auditFailed(violations: [violation])) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: stage, verifiedExecutable: PackageFileSystem.joinPath(stage, "app.exe"),
        environment: environment
      ) { path, _ async throws(PackageError) in
        switch PackageFileSystem.lastPathComponent(of: path) {
        case "app.exe": return DynamicDependencyAuditReport(externalDependencies: imports)
        case "Foundation.dll":
          return DynamicDependencyAuditReport(externalDependencies: ["_FoundationICU.dll"])
        default:
          return DynamicDependencyAuditReport(systemDependencies: ["KERNEL32.dll"])
        }
      }
    }
  }

  @Test func rejectsMissingSecondaryICURequiredByFoundationOrFromWrongRuntime() async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-missing-icu")
    defer { PackagingTestSupport.removeTree(temp) }
    let root = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes")
    let runtime = PackageFileSystem.joinPath(root, "6.4.3/usr/bin")
    let other = PackageFileSystem.joinPath(root, "6.4.2/usr/bin")
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    try makeRuntime(runtime, files: ["swiftCore.dll", "Foundation.dll"])
    try makeRuntime(other, files: ["swiftCore.dll", "_FoundationICU.dll"])
    let env = ["PATH": "\(runtime);\(other)", "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    let missing = PackageError.verificationFailed(
      reason: "Missing Swift runtime DLL _FoundationICU.dll required by Foundation.dll"
    )
    await #expect(throws: missing) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: stage, verifiedExecutable: PackageFileSystem.joinPath(stage, "app.exe"),
        environment: environment
      ) { path, _ async throws(PackageError) in
        let deps =
          PackageFileSystem.lastPathComponent(of: path) == "app.exe"
          ? ["Foundation.dll"] : ["_FoundationICU.dll"]
        return DynamicDependencyAuditReport(externalDependencies: deps)
      }
    }
  }

  @Test(arguments: [
    ("swiftCore.dll", "FoundationInternationalization.dll"),
    ("swiftCore.dll", "_FoundationICU.dll"),
    ("Foundation.dll", "Foundation.dll"),
    ("FoundationInternationalization.dll", "Foundation.dll"),
    ("FoundationInternationalization.dll", "dispatch.dll"),
    ("Foundation.dll", "_FoundationICU74.dll"),
  ])
  func rejectsUnauthorizedTransitiveFoundationImports(
    importer: String, dependency: String
  ) async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "windows-foundation-bad-transitive")
    defer { PackagingTestSupport.removeTree(temp) }
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.3/usr/bin")
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    try makeRuntime(
      runtime,
      files: [
        "swiftCore.dll", "Foundation.dll", "FoundationInternationalization.dll",
        "_FoundationICU.dll", "_FoundationICU74.dll", "dispatch.dll",
      ]
    )
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    await #expect(
      throws: PackageError.auditFailed(violations: ["\(importer) imports \(dependency)"])
    ) {
      _ = try await WindowsPackager.stageWindowsSwiftRuntime(
        into: stage, verifiedExecutable: PackageFileSystem.joinPath(stage, "app.exe"),
        environment: environment
      ) { path, _ async throws(PackageError) in
        let file = PackageFileSystem.lastPathComponent(of: path)
        if file == "app.exe" {
          return DynamicDependencyAuditReport(
            externalDependencies: ["swiftCore.dll", "Foundation.dll"]
          )
        }
        if file == importer {
          return DynamicDependencyAuditReport(externalDependencies: [dependency])
        }
        if file == "Foundation.dll", importer == "FoundationInternationalization.dll" {
          return DynamicDependencyAuditReport(
            externalDependencies: ["FoundationInternationalization.dll"]
          )
        }
        return DynamicDependencyAuditReport(systemDependencies: ["KERNEL32.dll"])
      }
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
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.3/usr/bin")
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    try makeRuntime(runtime, files: ["swiftCore.dll"])
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    let exe = PackageFileSystem.joinPath(stage, "app.exe")
    let exeImports = "Image has the following dependencies:\r\nswiftCore.dll\r\nKERNEL32.dll\r\n"
    let copied = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, verifiedExecutable: exe, environment: environment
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
    let runtime = PackageFileSystem.joinPath(temp, "Programs/Swift/Runtimes/6.4.3/usr/bin")
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: stage)
    try makeRuntime(
      runtime,
      files: [
        "Foundation.dll", "FoundationInternationalization.dll", "_FoundationICU.dll",
        "swiftDispatch.dll", "dispatch.dll", "swiftCore.dll",
      ]
    )
    let env = ["PATH": runtime, "LOCALAPPDATA": temp]
    let environment: (String) -> String? = { env[$0] }
    let exe = PackageFileSystem.joinPath(stage, "app.exe")
    let copied = try await WindowsPackager.stageWindowsSwiftRuntime(
      into: stage, verifiedExecutable: exe, environment: environment
    ) { path, _ async throws(PackageError) in
      switch PackageFileSystem.lastPathComponent(of: path) {
      case "app.exe":
        return DynamicDependencyAuditReport(
          externalDependencies: [
            "Foundation.dll", "FoundationInternationalization.dll", "swiftDispatch.dll",
            "dispatch.dll",
          ]
        )
      case "Foundation.dll":
        return DynamicDependencyAuditReport(
          externalDependencies: [
            "FoundationInternationalization.dll", "_FoundationICU.dll", "dispatch.dll",
          ]
        )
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
