import Testing

@testable import SerenaCLIKit

extension LinuxRuntimePackagingTests {
  private static func neededLines(_ names: [String]) -> String {
    names.map { "0x0000000000000001 (NEEDED) Shared library: [\($0)]" }.joined(separator: "\n")
  }

  @Test("Both the desktop launcher and the owner must be defined by the executable")
  func desktopLinkage() {
    let symbols = [
      "$s13SerenaDesktop0B11AppLauncherOMn D 352bd18 1c",
      "$s13SerenaDesktop0B11AppLauncherOMa T 1eacdf0 14",
      "$s14SerenaMainLoop0bC5OwnerCMn D 3528770 3c",
      "$s14SerenaMainLoop0bC5OwnerCMa T 1ccc6d4 14",
    ]
    let valid = symbols.joined(separator: "\n")
    #expect(LinuxPackager.linksDesktopMainLoop(symbols: valid))
    for symbol in symbols {
      #expect(!LinuxPackager.linksDesktopMainLoop(symbols: valid.replacing(symbol, with: "")))
    }
    #expect(!LinuxPackager.linksDesktopMainLoop(symbols: valid.replacing(" T ", with: " U ")))
    #expect(!LinuxPackager.linksDesktopMainLoop(symbols: valid.replacing(" D ", with: " A ")))
    #expect(!LinuxPackager.linksDesktopMainLoop(symbols: valid.replacing(" 14", with: " 0")))
  }

  @Test("Foundation, Internationalization, ICU, and Dispatch ELF provenance edges")
  func foundationRuntimeProvenance() throws {
    let exeDeps = [
      "libFoundation.so", "libFoundationInternationalization.so", "libFoundationEssentials.so",
      "libswiftDispatch.so", "libdispatch.so", "libswiftCore.so", "libc.so.6",
    ]
    #expect(throws: PackageError.self) {
      try LinuxPackager.swiftRuntimeImports(from: Self.neededLines(exeDeps), importer: nil)
    }
    #expect(
      try LinuxPackager.swiftRuntimeImports(
        from: Self.neededLines(exeDeps), importer: nil, linksDesktop: true
      ) == Array(exeDeps.dropLast())
    )
    let foundationOnlyDispatch = ["libFoundation.so", "libdispatch.so", "libc.so.6"]
    #expect(
      try LinuxPackager.swiftRuntimeImports(
        from: Self.neededLines(foundationOnlyDispatch), importer: nil, linksDesktop: true
      ) == ["libFoundation.so", "libdispatch.so"]
    )
    let foundationDeps = [
      "libFoundationInternationalization.so", "lib_FoundationICU.so", "libswiftDispatch.so",
      "libdispatch.so", "libFoundationEssentials.so",
    ]
    #expect(
      try LinuxPackager.swiftRuntimeImports(
        from: Self.neededLines(foundationDeps), importer: "libFoundation.so"
      ) == foundationDeps
    )
    let i18nDeps = ["lib_FoundationICU.so", "libFoundationEssentials.so"]
    #expect(
      try LinuxPackager.swiftRuntimeImports(
        from: Self.neededLines(i18nDeps), importer: "libFoundationInternationalization.so"
      ) == i18nDeps
    )

    let rejectedEdges: [(importer: String?, deps: [String])] = [
      (nil, ["lib_FoundationICU.so", "libc.so.6"]),
      (nil, ["libFoundation.so", "lib_FoundationICU.so"]),
      (nil, ["libFoundationInternationalization.so", "libc.so.6"]),
      ("libswiftCore.so", ["libFoundation.so"]),
      ("libswiftCore.so", ["libFoundationInternationalization.so"]),
      ("libswiftCore.so", ["lib_FoundationICU.so"]),
      ("libFoundationInternationalization.so", ["libFoundation.so"]),
      ("libFoundationInternationalization.so", ["libdispatch.so"]),
      ("libFoundation.so", ["libFoundation.so"]),
      (nil, ["libFoundation.so.1"]),
      ("libFoundation.so", ["lib_FoundationICU.so.74"]),
      (nil, ["libFoundation.so", "libFoundationExtra.so"]),
    ]
    for entry in rejectedEdges {
      #expect(throws: PackageError.self) {
        try LinuxPackager.swiftRuntimeImports(
          from: Self.neededLines(entry.deps), importer: entry.importer, linksDesktop: true
        )
      }
    }
  }

  @Test("Verified Foundation runtime closure passes ldd audit and blocks host/spoofed copies")
  func foundationStagedLddVerification() throws {
    let root = "/tmp/Example.AppDir/usr/lib"
    let bundled = [
      "libFoundation.so", "libFoundationInternationalization.so", "lib_FoundationICU.so",
      "libFoundationEssentials.so", "libswiftDispatch.so", "libdispatch.so",
      "libBlocksRuntime.so", "libswiftCore.so",
    ]
    let trace = bundled.map { "\($0) => \(root)/\($0) (0x1234)" }.joined(separator: "\n")

    let staticReport = DynamicDependencyAudit.parseLddOutput(trace, bundleLibraryPrefix: root)
    #expect(
      staticReport.externalDependencies == [
        "\(root)/libFoundation.so",
        "\(root)/libFoundationInternationalization.so",
        "\(root)/lib_FoundationICU.so",
        "\(root)/libdispatch.so",
      ]
    )

    let verified = DynamicDependencyAudit.parseLddOutput(
      trace, bundleLibraryPrefix: root, bundledSwiftRuntime: bundled
    )
    #expect(verified.isPure)
    #expect(verified.bundleRelativeDependencies == bundled.map { "\(root)/\($0)" })

    let candidates = try DynamicDependencyAudit.linuxRuntimeCandidates(fromLddOutput: trace)
    #expect(Set(candidates.keys) == Set(bundled))

    let hostCopy = trace.replacing(
      "libFoundation.so => \(root)/libFoundation.so",
      with: "libFoundation.so => /usr/lib/swift/linux/libFoundation.so"
    )
    #expect(
      !DynamicDependencyAudit.parseLddOutput(
        hostCopy, bundleLibraryPrefix: root, bundledSwiftRuntime: bundled
      ).isPure
    )

    for spoofed in [
      "libFoundation.so.1", "lib_FoundationICU.so.74", "libFoundationExtra.so",
      "libFoundationInternationalization.so.1",
    ] {
      let line = "\(spoofed) => \(root)/\(spoofed) (0x1234)"
      #expect(throws: PackageError.self) {
        try DynamicDependencyAudit.linuxRuntimeCandidates(fromLddOutput: line)
      }
      #expect(
        !DynamicDependencyAudit.parseLddOutput(
          "\(trace)\n\(line)", bundleLibraryPrefix: root, bundledSwiftRuntime: bundled
        ).isPure
      )
    }
  }

  @Test("Path-qualified host runtime SONAMEs and slashed libswift paths cannot bypass ldd audit")
  func pathQualifiedAndSlashedRuntimeSonamesRejected() {
    #expect(!DynamicDependencyAudit.isLinuxSwiftRuntime("libswiftDir/evil.so"))
    #expect(!DynamicDependencyAudit.isLinuxSwiftRuntime("/usr/lib/swift/linux/libswiftCore.so"))

    let root = "/tmp/Example.AppDir/usr/lib"
    let baseTrace = "libswiftCore.so => \(root)/libswiftCore.so (0x1234)"
    let bypassLines = [
      "/usr/lib/swift/linux/libFoundationEssentials.so"
        + " => /usr/lib/swift/linux/libFoundationEssentials.so (0x1234)",
      "/usr/lib/swift/linux/libFoundationEssentials.so (0x1234)",
      "/usr/lib/swift/linux/libBlocksRuntime.so"
        + " => /usr/lib/swift/linux/libBlocksRuntime.so (0x1234)",
      "/usr/lib/swift/linux/libBlocksRuntime.so => \(root)/libBlocksRuntime.so (0x1234)",
      "/usr/lib/swift/linux/libswiftCore.so => /usr/lib/swift/linux/libswiftCore.so (0x1234)",
      "libswiftDir/evil.so => \(root)/libswiftDir/evil.so (0x1234)",
      "libswiftDir/evil.so => /usr/lib/libswiftDir/evil.so (0x1234)",
    ]
    for line in bypassLines {
      let staged = DynamicDependencyAudit.parseLddOutput(
        "\(baseTrace)\n\(line)",
        bundleLibraryPrefix: root,
        bundledSwiftRuntime: ["libswiftCore.so"]
      )
      #expect(!staged.isPure, "Staged audit unexpectedly accepted: \(line)")
      let raw = DynamicDependencyAudit.parseLddOutput(line, bundleLibraryPrefix: root)
      #expect(!raw.isPure, "Static audit unexpectedly accepted: \(line)")
    }
    let slashedBundled = DynamicDependencyAudit.parseLddOutput(
      "libswiftDir/evil.so => \(root)/libswiftDir/evil.so (0x1234)",
      bundleLibraryPrefix: root,
      bundledSwiftRuntime: ["libswiftDir/evil.so"]
    )
    #expect(!slashedBundled.isPure)
  }

  @Test("Linux runtime staging verifies transitive Foundation/overlay Dispatch edges")
  func stageSwiftRuntimeVerifiesTransitiveDispatchEdges() async throws {
    let temp = try PackagingTestSupport.makeTempDir(prefix: "linux-stage-edges")
    defer { PackagingTestSupport.removeTree(temp) }
    let toolchain = PackageFileSystem.joinPath(temp, "toolchain/usr/lib/swift/linux")
    let stage = PackageFileSystem.joinPath(temp, "stage")
    try PackageFileSystem.createDirectory(at: toolchain)
    try PackageFileSystem.createDirectory(at: stage)
    let libs = [
      "libFoundation.so", "libFoundationInternationalization.so", "lib_FoundationICU.so",
      "libswiftDispatch.so", "libdispatch.so", "libswift_Concurrency.so", "libswiftCore.so",
    ]
    var candidates: [String: String] = [:]
    for lib in libs {
      let path = PackageFileSystem.joinPath(toolchain, lib)
      try PackageFileSystem.writeUTF8(lib, to: path)
      candidates[lib] = path
    }
    let binary = PackageFileSystem.joinPath(temp, "App")
    try PackageFileSystem.writeUTF8("elf", to: binary)

    // Positive: executable -> libFoundation.so -> libdispatch.so + lib_FoundationICU.so.
    let copied = try await LinuxPackager.stageSwiftRuntime(
      binary: binary, candidates: candidates, destination: stage, runtimeRoots: [toolchain],
      linksDesktop: true
    ) { path in
      switch PackageFileSystem.lastPathComponent(of: path) {
      case "App":
        return Self.neededLines([
          "libFoundation.so", "libFoundationInternationalization.so", "libdispatch.so",
          "libswift_Concurrency.so", "libswiftCore.so", "libc.so.6",
        ])
      case "libFoundation.so":
        return Self.neededLines([
          "libFoundationInternationalization.so", "lib_FoundationICU.so",
          "libswiftDispatch.so", "libdispatch.so", "libswiftCore.so",
        ])
      case "libFoundationInternationalization.so":
        return Self.neededLines(["lib_FoundationICU.so", "libswiftCore.so"])
      case "libswiftDispatch.so", "libswift_Concurrency.so":
        return Self.neededLines(["libdispatch.so", "libswiftCore.so"])
      default:
        return Self.neededLines(["libc.so.6"])
      }
    }
    #expect(copied == libs.sorted())

    // Negative: direct libdispatch.so paired with libFoundation.so or libswiftDispatch.so whose
    // own ELF DT_NEEDED lacks libdispatch.so (even though libswift_Concurrency.so imports it).
    for partner in ["libFoundation.so", "libswiftDispatch.so"] {
      let badStage = PackageFileSystem.joinPath(temp, "bad-\(partner)")
      try PackageFileSystem.createDirectory(at: badStage)
      let subset = [partner, "libdispatch.so", "libswift_Concurrency.so"]
      let subsetCandidates = candidates.filter { subset.contains($0.key) }
      let expectedError = PackageError.auditFailed(violations: ["\(binary) imports libdispatch.so"])
      await #expect(throws: expectedError) {
        _ = try await LinuxPackager.stageSwiftRuntime(
          binary: binary, candidates: subsetCandidates, destination: badStage,
          runtimeRoots: [toolchain], linksDesktop: true
        ) { path in
          switch PackageFileSystem.lastPathComponent(of: path) {
          case "App":
            return Self.neededLines([partner, "libdispatch.so", "libswift_Concurrency.so"])
          case "libswift_Concurrency.so":
            return Self.neededLines(["libdispatch.so"])
          default:
            return Self.neededLines(["libc.so.6"])
          }
        }
      }
    }
  }
}
