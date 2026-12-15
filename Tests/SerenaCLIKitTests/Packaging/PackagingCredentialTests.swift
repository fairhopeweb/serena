import Testing

@testable import SerenaCLIKit

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("Signing credential boundaries")
struct PackagingCredentialTests {
  @Test("The payload cannot contain the API key, even through a linked copy root")
  func credentialInTree() async throws {
    let root = try PackagingTestSupport.makeTempDir(prefix: "credential-input")
    defer { PackagingTestSupport.removeTree(root) }
    let tree = "\(root)/Vendor.framework"
    let credential = "\(tree)/Keys/AuthKey.p8"
    try PackageFileSystem.createDirectory(at: "\(tree)/Keys")
    try PackageFileSystem.writeUTF8("dummy", to: credential)
    var roots = [tree]
    #if !os(Windows)
      let link = "\(root)/Linked.framework"
      try PackageFileSystem.createSymbolicLink(at: link, destination: tree)
      roots.append(link)
    #endif
    for source in roots {
      let resources = [StagedResource(source: source, destination: "runtime")]
      let helpers = [
        HelperBinary(
          source: "\(source)/Keys/AuthKey.p8", destination: "tools/runner",
          signing: .signWithEntitlements("runner.plist"))
      ]
      for manifest in [
        SerenaAppManifest(stagedResources: resources),
        SerenaAppManifest(embeddedFrameworks: [source]),
        SerenaAppManifest(helperBinaries: helpers),
      ] {
        let options = PackageOptions(
          product: "Demo", format: .dmg, outputDirectory: "\(root)/out", manifest: manifest,
          notarizeKey: credential, notarizeKeyID: "dummy", notarizeIssuer: "dummy")
        let context = try await AppPackager.resolveContext(for: options)
        #expect(throws: PackageError.self) {
          try context.protectCredentials(binaryPath: "\(root)/App", resourceBundles: [])
        }
      }
    }
    #expect(!PackageFileSystem.fileExists(at: "\(root)/out"))
    #expect(try PackageFileSystem.readBytes(at: credential) == Array("dummy".utf8))
  }

  #if !os(Windows)
    @Test("Hard-linked credentials are excluded from copied resource trees")
    func linkedCredential() throws {
      let root = try PackagingTestSupport.makeTempDir(prefix: "credential-hardlink")
      defer { PackagingTestSupport.removeTree(root) }
      let source = "\(root)/payload"
      let secret = "\(root)/AuthKey.p8"
      try PackageFileSystem.createDirectory(at: source)
      try PackageFileSystem.writeUTF8("dummy", to: secret)
      try PackageFileSystem.validateCopySources([source], excluding: [secret])
      try FileManager.default.linkItem(atPath: secret, toPath: "\(source)/nested")
      #expect(throws: PackageError.self) {
        try PackageFileSystem.validateCopySources([source], excluding: [secret])
      }
    }
  #endif

  @Test("Single-binary outputs and bundles are checked before any file is overwritten")
  func singleBinary() async throws {
    let root = try PackagingTestSupport.makeTempDir(prefix: "credential-output")
    defer { PackagingTestSupport.removeTree(root) }
    let source = "\(root)/input"
    let output = "\(root)/output"
    let binary = "\(source)/Demo"
    let bundle = "\(source)/Runtime.bundle"
    try PackageFileSystem.createDirectory(at: bundle)
    try PackageFileSystem.writeUTF8("new", to: binary)
    try PackageFileSystem.createDirectory(at: "\(output)/Runtime.bundle")
    try PackageFileSystem.writeUTF8("sentinel", to: "\(output)/Demo")
    let keychain = "\(output)/Runtime.bundle/Local.keychain-db"
    try PackageFileSystem.writeUTF8("dummy", to: keychain)
    let nested = "\(bundle)/Local.keychain-db"
    try PackageFileSystem.writeUTF8("source", to: nested)
    for path in ["\(output)/Demo", keychain, nested, binary] {
      let options = PackageOptions(
        product: "Demo", format: .singleBinary, outputDirectory: output, prebuiltBinaryPath: binary,
        strip: false, sign: .none, keychainPath: path, verify: false)
      let context = try await AppPackager.resolveContext(for: options)
      await #expect(throws: PackageError.self) {
        try await AppPackager.packageForFormat(
          context: context, binaryPath: binary, resourceBundles: [bundle])
      }
      #expect(try PackageFileSystem.readBytes(at: "\(output)/Demo") == Array("sentinel".utf8))
      #expect(try PackageFileSystem.readBytes(at: keychain) == Array("dummy".utf8))
    }
  }
}
