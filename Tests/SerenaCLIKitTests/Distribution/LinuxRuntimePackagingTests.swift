import Testing

@testable import SerenaCLIKit

@Suite("Linux Swift runtime provenance")
struct LinuxRuntimePackagingTests {
  @Test("Only an executor, the overlay, or an executable linking the overlay can import Dispatch")
  func directImports() throws {
    let dispatch = "0x0000000000000001 (NEEDED) Shared library: [libdispatch.so]"
    let overlay = "0x0000000000000001 (NEEDED) Shared library: [libswiftDispatch.so]"
    let paired = "\(dispatch)\n\(overlay)"
    let imports = try LinuxPackager.swiftRuntimeImports(from: paired, importer: nil)
    #expect(imports == ["libdispatch.so", "libswiftDispatch.so"])
    for importer in ["libswift_Concurrency.so", "libswiftDispatch.so"] {
      let runtime = try LinuxPackager.swiftRuntimeImports(from: dispatch, importer: importer)
      #expect(runtime == ["libdispatch.so"])
    }
    #expect(throws: PackageError.self) {
      try LinuxPackager.swiftRuntimeImports(from: paired, importer: "libswiftCore.so")
    }
    for invalid in [dispatch, "", "(NEEDED) invalid", "(NEEDED) [/tmp/libdispatch.so]"] {
      #expect(throws: PackageError.self) {
        try LinuxPackager.swiftRuntimeImports(from: invalid, importer: nil)
      }
    }
  }

  @Test("Resolve every staged runtime by its exact SONAME and path; no exception for static audits")
  func sidecarResolution() throws {
    let root = "/tmp/Example.AppDir/usr/lib"
    let names = ["libdispatch.so", "libswift_Concurrency.so", "libBlocksRuntime.so"]
    let lines = names.map { "\($0) => \(root)/\($0) (0x1234)" }
    let trace = lines.joined(separator: "\n")
    let strict = DynamicDependencyAudit.parseLddOutput(trace, bundleLibraryPrefix: root)
    #expect(strict.externalDependencies == ["\(root)/libdispatch.so"])
    func audit(_ output: String) -> DynamicDependencyAuditReport {
      DynamicDependencyAudit.parseLddOutput(
        output, bundleLibraryPrefix: root, bundledSwiftRuntime: names
      )
    }
    #expect(audit(trace).isPure)
    #expect(audit(trace).bundleRelativeDependencies == names.map { "\(root)/\($0)" })
    #expect(!audit(lines.dropLast().joined(separator: "\n")).isPure)
    for extra in [
      "libdispatch.so => /usr/lib/swift/linux/libdispatch.so",
      "libdispatch.so => \(root)-other/libdispatch.so",
      "libdispatch.so => \(root)/../lib/libdispatch.so",
      "libdispatch.so => not found", "libdispatch.so.1 => \(root)/libdispatch.so.1",
      "libother.so => \(root)/libdispatch.so", "libdispatch.so => \(root)/libother.so",
      "libswiftCore.so => /usr/lib/swift/linux/libswiftCore.so",
      "lib_FoundationICU.so => \(root)/lib_FoundationICU.so",
    ] {
      #expect(!audit("\(trace)\n\(extra)").isPure, "\(extra)")
    }
  }

  @Test("Unsupported Swift runtime variants cannot bypass staging or verification")
  func unsupportedSonames() {
    let root = "/usr/lib/swift/linux"
    for name in ["libBlocksRuntime.so.0", "libswiftCore.so.1", "libFoundationEssentials.so.2"] {
      let line = "\(name) => \(root)/\(name)"
      #expect(throws: PackageError.self) {
        try DynamicDependencyAudit.linuxRuntimeCandidates(fromLddOutput: line)
      }
      #expect(!DynamicDependencyAudit.parseLddOutput(line).isPure)
      let staged = DynamicDependencyAudit.parseLddOutput(
        "libswiftCore.so => \(root)/libswiftCore.so\n\(line)",
        bundleLibraryPrefix: root, bundledSwiftRuntime: ["libswiftCore.so"]
      )
      #expect(staged.externalDependencies == ["\(root)/\(name)"])
    }
  }

  @Test("Loader traces cannot nominate aliases, missing, ambiguous, or path-qualified runtimes")
  func runtimeCandidates() throws {
    let path = "/usr/lib/swift/linux/libdispatch.so"
    let trace = "libdispatch.so => \(path) (0x1234)"
    let candidates = try DynamicDependencyAudit.linuxRuntimeCandidates(fromLddOutput: trace)
    #expect(candidates == ["libdispatch.so": path])
    for invalid in [
      "libdispatch.so => /usr/lib/swift/linux/libfoo.so", "libdispatch.so => not found",
      "libdispatch.so => /tmp/../libdispatch.so", "\(trace)\n\(trace)",
      "libdispatch.so => $ORIGIN/libdispatch.so", "libdispatch.so.1 => \(path).1", path,
    ] {
      #expect(throws: PackageError.self) {
        try DynamicDependencyAudit.linuxRuntimeCandidates(fromLddOutput: invalid)
      }
    }
  }

  #if os(Linux)
    private static func dynamicTarballFixture(
      for mode: String
    ) -> (source: String, options: [String]) {
      switch mode {
      case "overlay":
        return ("import Dispatch\nprint(DispatchTime.now().uptimeNanoseconds > 0)", [])
      case "foundation":
        return (
          """
          import Dispatch
          import Foundation
          import Synchronization
          let ran = Mutex(false)
          DispatchQueue.main.async { ran.withLock { $0 = true } }
          _ = RunLoop.main.run(mode: .default, before: Date())
          print(ran.withLock { $0 })
          """, []
        )
      default:
        return (
          """
          @main struct Main { static func main() async { print(true) } }
          """, ["-parse-as-library"]
        )
      }
    }

    @Test("Installed binaries must find the staged Swift libraries without AppRun")
    func installedRuntimeLookup() async throws {
      let root = PackageFileSystem.makeTemporaryPath(in: "/tmp", prefix: "installed-runtime")
      let bin = "\(root)/bin"
      let libraries = "\(root)/lib/Probe"
      try PackageFileSystem.createDirectory(at: bin)
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      try PackageFileSystem.createDirectory(at: libraries)
      let source = "\(root)/probe.swift"
      try PackageFileSystem.writeUTF8("print(42)", to: source)
      let binary = "\(bin)/Probe"
      _ = try await PackageCommandRunner.run("swiftc", arguments: [source, "-o", binary])
      let trace = try await PackageCommandRunner.run("ldd", arguments: [binary])
      let dependencies = try DynamicDependencyAudit.linuxRuntimeCandidates(
        fromLddOutput: trace.stdout)
      let copied = try await LinuxPackager.stageSwiftRuntime(
        binary: binary, candidates: dependencies, destination: libraries
      )
      let unpatched = try await LinuxPackager.runLddAudit(
        binaryPath: binary, bundleLibraryPrefix: libraries, bundledSwiftRuntime: copied
      )
      #expect(!unpatched.isPure)
      let rpath = LinuxPackager.linuxRuntimeRPath(for: .deb, productName: "Probe")
      _ = try await PackageCommandRunner.run(
        "swiftc",
        arguments: [
          source, "-o", binary, "-no-toolchain-stdlib-rpath", "-Xlinker", "-rpath", "-Xlinker",
          rpath,
        ]
      )
      let installed = try await LinuxPackager.runLddAudit(
        binaryPath: binary, bundleLibraryPrefix: libraries, bundledSwiftRuntime: copied
      )
      #expect(installed.isPure)
      #expect(installed.bundleRelativeDependencies.count == copied.count)
    }

    @Test(
      "Extract and run a dynamic Swift tarball",
      arguments: ["concurrency", "overlay", "foundation"]
    )
    func dynamicTarball(mode: String) async throws {
      let root = PackageFileSystem.makeTemporaryPath(in: "/tmp", prefix: "runtime-test")
      try PackageFileSystem.createDirectory(at: root)
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let fixture = Self.dynamicTarballFixture(for: mode)
      try PackageFileSystem.writeUTF8(fixture.source, to: "\(root)/probe.swift")
      _ = try await PackageCommandRunner.run(
        "swiftc", arguments: fixture.options + ["\(root)/probe.swift", "-o", "\(root)/Probe"]
      )
      var options = PackageOptions(
        product: "Probe", format: .tarball, outputDirectory: "\(root)/dist",
        prebuiltBinaryPath: "\(root)/Probe", displayName: "Probe", verify: true
      )
      if mode == "foundation" {
        for verify in [true, false] {
          options.verify = verify
          await #expect(
            throws: PackageError.auditFailed(
              violations: ["executable imports libFoundation.so"])
          ) {
            try await AppPackager.package(options)
          }
        }
        options.staticSwiftStdlib = true
        await #expect(
          throws: PackageError.verificationFailed(
            reason: "--static-swift-stdlib requires a statically linked Swift runtime")
        ) {
          try await AppPackager.package(options)
        }
        return
      }
      let result = try await AppPackager.package(options)
      #expect(result.verified && result.auditReport?.isPure == true)
      #expect(result.embeddedLibraries.contains("libswiftDispatch.so") == (mode != "concurrency"))
      #expect(!result.embeddedLibraries.contains("libFoundation.so"))
      #expect(!result.embeddedLibraries.contains("libFoundationInternationalization.so"))
      #expect(!result.embeddedLibraries.contains("lib_FoundationICU.so"))
      #expect(result.embeddedLibraries.contains("libBlocksRuntime.so"))
      #expect(result.embeddedLibraries.contains("libdispatch.so"))
      _ = try await PackageCommandRunner.run(
        "tar", arguments: ["-xzf", result.artifactPath, "-C", root]
      )
      let app = "\(root)/Probe.AppDir"
      let run = try await PackageCommandRunner.run("sh", arguments: ["\(app)/AppRun"])
      #expect(run.stdout == "true\n")
      let libraries = "\(app)/usr/lib"
      let binary = "\(app)/usr/bin/Probe"
      let trace = try await PackageCommandRunner.run(
        "ldd", arguments: [binary], environmentOverrides: ["LD_LIBRARY_PATH": libraries]
      )
      let resolutions = try DynamicDependencyAudit.linuxRuntimeCandidates(
        fromLddOutput: trace.stdout)
      for name in result.embeddedLibraries { #expect(resolutions[name] == "\(libraries)/\(name)") }
      // Even identical bytes in a different directory are not toolchain provenance.
      try PackageFileSystem.createDirectory(at: "\(root)/other")
      await #expect(throws: PackageError.self) {
        try await LinuxPackager.stageSwiftRuntime(
          binary: binary, candidates: resolutions, destination: "\(root)/other"
        )
      }
    }
  #endif
}
