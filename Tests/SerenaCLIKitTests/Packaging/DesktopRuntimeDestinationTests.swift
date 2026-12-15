import Testing

@testable import SerenaCLIKit

@Suite("Desktop runtime destinations")
struct DesktopRuntimeDestinationTests {
  @Test(arguments: [true, false])
  func rejectsDesktopWithoutWindowsStaging(verify: Bool) async throws {
    let symbols = "_dispatch_get_main_queue_port_4CF\0_dispatch_main_queue_callback_4CF\0"
    var formats: [PackageFormat] = [.singleBinary]
    #if !os(Windows)
      formats += [.portableWin, .msix, .installerWin]
    #endif
    try await Self.checkRejected(
      image: [0x4D, 0x5A] + symbols.utf8, formats: formats, verify: verify,
      expected: "A Windows desktop executable requires a Windows host")
  }

  @Test(arguments: [true, false])
  func rejectsDesktopWithoutLinuxStaging(verify: Bool) async throws {
    let symbols = "libFoundation.so\0$s10Foundation7RunLoopCMa\0$s10Foundation7RunLoopC4mainACvgZ\0"
    var formats: [PackageFormat] = [.singleBinary]
    #if !os(Linux)
      formats += [.tarball, .appImage, .deb, .rpm, .flatpak]
    #endif
    try await Self.checkRejected(
      image: [0x7F, 0x45, 0x4C, 0x46] + symbols.utf8, formats: formats, verify: verify,
      expected: "A dynamic Linux desktop executable requires a Linux host")
  }

  private static func checkRejected(
    image: [UInt8], formats: [PackageFormat], verify: Bool, expected: String
  ) async throws {
    let root = try PackagingTestSupport.makeTempDir(prefix: "desktop-destination")
    defer { PackagingTestSupport.removeTree(root) }
    let source = PackageFileSystem.joinPath(root, "desktop")
    let output = PackageFileSystem.joinPath(root, "stage")
    try PackageFileSystem.writeBytes(image, to: source)
    for format in formats {
      let options = PackageOptions(
        product: "desktop", format: format, outputDirectory: output, prebuiltBinaryPath: source,
        strip: false, verify: verify)
      do {
        _ = try await AppPackager.package(options)
        Issue.record("Unexpected desktop packaging success for \(format.rawValue)")
      } catch PackageError.invalidConfiguration(let message) {
        #expect(message.hasPrefix(expected))
      }
      #expect(!PackageFileSystem.isDirectory(at: output))
    }
  }
}
