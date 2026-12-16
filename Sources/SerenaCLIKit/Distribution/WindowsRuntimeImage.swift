private import SerenaCore

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

extension WindowsPackager {
  internal static let mainLoopSwiftVersion = "6.4.4"

  /// Check every executable and runtime image against the package target before COFF inspection.
  /// PE stores the file offset of its signature as a little-endian DWORD at DOS offset 0x3c.
  internal static func windowsImage(
    at path: String, architecture: String = windowsArchLabel
  ) throws(PackageError) -> Data {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe),
      data.count >= 64, data[0] == 0x4D, data[1] == 0x5A
    else {
      throw .verificationFailed(reason: "Invalid Windows executable image: \(path)")
    }
    let offset = (0..<4).reduce(0) { $0 | (Int(data[0x3C + $1]) << (8 * $1)) }
    guard offset >= 64, offset <= data.count - 24,
      data[offset..<(offset + 4)].elementsEqual([0x50, 0x45, 0, 0])
    else {
      throw .verificationFailed(reason: "Invalid PE header: \(path)")
    }
    let machine = UInt16(data[offset + 4]) | (UInt16(data[offset + 5]) << 8)
    guard
      (architecture == "x86_64" && machine == 0x8664)
        || (architecture == "arm64" && machine == 0xAA64)
    else {
      throw .verificationFailed(
        reason: "PE architecture mismatch, expected \(architecture): \(path)")
    }
    return data
  }

  /// The owner resolves both private entry points dynamically from these two C strings.
  internal static func usesWindowsMainLoop(_ image: Data) -> Bool {
    ["get_main_queue_port", "main_queue_callback"].allSatisfy { name in
      image.range(of: Data("_dispatch_\(name)_4CF\0".utf8)) != nil
    }
  }

  internal static func verifyMainLoopDispatch(in directory: String) async throws(PackageError) {
    let path = PackageFileSystem.joinPath(directory, "dispatch.dll")
    let result = try await PackageCommandRunner.run(
      "certutil.exe", arguments: ["-hashfile", path, "SHA256"])
    guard Self.matchesMainLoopDispatchDigest(result.stdout) else {
      throw .verificationFailed(
        reason: "Unexpected Swift \(mainLoopSwiftVersion) dispatch.dll digest")
    }
  }

  // CertUtil localizes its surrounding text and may separate digest bytes with spaces.
  internal static func matchesMainLoopDispatchDigest(_ output: String) -> Bool {
    output.split(whereSeparator: \.isNewline).contains {
      String($0.filter { !$0.isWhitespace }).lowercasedASCII() == Self.mainLoopDispatchDigest
    }
  }

  private static let mainLoopDispatchDigest =
    "f8b39fd71546eccfcf2cb440940e5ef70b9e37a71b3e8cd73bdfccaacd9a3b15"
}
