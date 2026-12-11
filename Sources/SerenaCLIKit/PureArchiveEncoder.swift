private import SerenaRender

/// Single file or directory entry for pure-Swift POSIX `ustar` tar archive generation.
public struct PureTarEntry: Sendable, Equatable {
  public var path: String
  public var data: [UInt8]
  public var mode: UInt32
  public var isDirectory: Bool
  public var mtime: UInt64

  public init(
    path: String,
    data: [UInt8] = [],
    mode: UInt32? = nil,
    isDirectory: Bool = false,
    mtime: UInt64 = 1_700_000_000
  ) {
    self.path = path
    self.data = isDirectory ? [] : data
    self.mode = mode ?? (isDirectory ? 0o755 : 0o644)
    self.isDirectory = isDirectory
    self.mtime = mtime
  }
}

/// Single member for pure-Swift GNU/BSD `ar` archive encoding (used for Debian `.deb` files).
public struct PureARMember: Sendable, Equatable {
  public var name: String
  public var data: [UInt8]
  public var mtime: UInt64
  public var mode: UInt32

  public init(
    name: String,
    data: [UInt8],
    mtime: UInt64 = 1_700_000_000,
    mode: UInt32 = 0o100644
  ) {
    self.name = name
    self.data = data
    self.mtime = mtime
    self.mode = mode
  }
}

/// Pure-Swift, zero-dependency POSIX `ustar` tar, RFC 1952 gzip (STORED DEFLATE + IEEE CRC32),
/// GNU/BSD `ar`, and RFC 1321 MD5 encoders for cross-platform Debian `.deb` synthesis.
public enum PureArchiveEncoder {
  /// Eight-byte `ar` global header magic (`"!<arch>\n"`).
  public static let arMagic: [UInt8] = Array("!<arch>\n".utf8)

  /// Deterministic Debian `debian-binary` format version payload (`"2.0\n"`).
  public static let debianBinaryPayload: [UInt8] = Array("2.0\n".utf8)

  /// Maximum 11-octal-digit value representable in POSIX `ustar` `size` and `mtime` fields
  /// (`0o77_777_777_777 == (1 << 33) - 1`).
  public static let maxUstarOctalValue: UInt64 = 0o77_777_777_777

  /// Maximum `ar` member payload size (10 ASCII decimal digits).
  public static let maxARSize: UInt64 = 9_999_999_999

  /// Maximum `ar` member mtime (12 ASCII decimal digits).
  public static let maxARMTime: UInt64 = 999_999_999_999

  /// Maximum `ar` member octal mode (8 ASCII octal digits).
  public static let maxARMode: UInt32 = 0o77_777_777

  /// Validates that `size` and `mtime` fit inside POSIX `ustar` 11-octal-digit header fields.
  public static func validateUstarLimits(size: UInt64, mtime: UInt64) throws(PackageError) {
    guard size <= Self.maxUstarOctalValue else {
      throw .invalidConfiguration(
        "Tar entry size \(size) exceeds POSIX ustar maximum (\(Self.maxUstarOctalValue) bytes)"
      )
    }
    guard mtime <= Self.maxUstarOctalValue else {
      throw .invalidConfiguration(
        "Tar entry mtime \(mtime) exceeds POSIX ustar maximum (\(Self.maxUstarOctalValue))"
      )
    }
  }

  /// Encodes `entries` into a POSIX.1-1988 `ustar` tar archive with 512-byte blocks and a
  /// 1024-byte zero trailer, rejecting duplicate, absolute, traversal, and oversized entries.
  public static func encodeTar(_ entries: [PureTarEntry]) throws(PackageError) -> [UInt8] {
    var out: [UInt8] = []
    var seenKeys: Set<String> = []
    for entry in entries {
      let normalizedPath = try Self.validateTarPath(entry.path, isDirectory: entry.isDirectory)
      let dedupKey = Self.canonicalTarDeduplicationKey(normalizedPath)
      guard seenKeys.insert(dedupKey).inserted else {
        throw .invalidPath(
          field: "tar entry",
          path: entry.path,
          reason: "duplicate archive path '\(dedupKey)'"
        )
      }
      let (prefix, name) = try Self.splitUstarPath(normalizedPath)
      let header = try Self.makeUstarHeader(
        name: name,
        prefix: prefix,
        mode: entry.mode,
        size: entry.isDirectory ? 0 : UInt64(entry.data.count),
        mtime: entry.mtime,
        isDirectory: entry.isDirectory
      )
      out.append(contentsOf: header)
      if !entry.isDirectory && !entry.data.isEmpty {
        out.append(contentsOf: entry.data)
        let rem = entry.data.count % 512
        if rem != 0 {
          out.append(contentsOf: repeatElement(UInt8(0), count: 512 - rem))
        }
      }
    }
    out.append(contentsOf: repeatElement(UInt8(0), count: 1_024))
    return out
  }

  /// Encodes `data` into a deterministic RFC 1952 gzip stream using RFC 1951 STORED DEFLATE
  /// blocks and IEEE 802.3 CRC32.
  public static func encodeGzip(_ data: [UInt8]) -> [UInt8] {
    var out: [UInt8] = []
    let blockCount = max((data.count + 65_534) / 65_535, 1)
    out.reserveCapacity(18 + data.count + blockCount * 5)

    // RFC 1952 10-byte header: ID1, ID2, CM=8, FLG=0, MTIME=0, XFL=0, OS=3 (Unix)
    out.append(contentsOf: [0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03])

    if data.isEmpty {
      out.append(contentsOf: [0x01, 0x00, 0x00, 0xFF, 0xFF])
    } else {
      var offset = 0
      while offset < data.count {
        let chunkLen = min(65_535, data.count - offset)
        let isFinal = (offset + chunkLen) >= data.count
        out.append(isFinal ? 0x01 : 0x00)
        let len = UInt16(chunkLen)
        let nlen = ~len
        Self.appendUInt16LE(len, to: &out)
        Self.appendUInt16LE(nlen, to: &out)
        out.append(contentsOf: data[offset..<(offset + chunkLen)])
        offset += chunkLen
      }
    }

    let crc = PNGCodec.crc32(data)
    let isize = UInt32(truncatingIfNeeded: data.count)
    Self.appendUInt32LE(crc, to: &out)
    Self.appendUInt32LE(isize, to: &out)
    return out
  }

  /// Encodes `members` into a standard GNU/BSD `ar` archive with 60-byte ASCII headers and
  /// 2-byte newline alignment padding, rejecting duplicates, `/` in names, and field overflows.
  public static func encodeAR(_ members: [PureARMember]) throws(PackageError) -> [UInt8] {
    var out: [UInt8] = Self.arMagic
    var seenNames: Set<String> = []
    for member in members {
      guard seenNames.insert(member.name).inserted else {
        throw .invalidPath(
          field: "ar member",
          path: member.name,
          reason: "duplicate archive member name"
        )
      }
      let header = try Self.makeARHeader(member)
      out.append(contentsOf: header)
      out.append(contentsOf: member.data)
      if (member.data.count & 1) == 1 {
        out.append(0x0A)
      }
    }
    return out
  }

  /// Assembles a spec-compliant Debian `.deb` binary package containing `debian-binary`,
  /// `control.tar.gz`, and `data.tar.gz`.
  public static func encodeDebianPackage(
    controlEntries: [PureTarEntry],
    dataEntries: [PureTarEntry]
  ) throws(PackageError) -> [UInt8] {
    let controlTar = try Self.encodeTar(controlEntries)
    let controlTarGz = Self.encodeGzip(controlTar)
    let dataTar = try Self.encodeTar(dataEntries)
    let dataTarGz = Self.encodeGzip(dataTar)
    return try Self.encodeAR([
      PureARMember(name: "debian-binary", data: Self.debianBinaryPayload),
      PureARMember(name: "control.tar.gz", data: controlTarGz),
      PureARMember(name: "data.tar.gz", data: dataTarGz),
    ])
  }

  /// Computes a lowercase 32-hex-character RFC 1321 MD5 digest for Debian `md5sums` entries.
  public static func md5Hex(_ data: [UInt8]) -> String {
    let digest = Self.computeMD5(data)
    let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)
    var chars: [UInt8] = []
    chars.reserveCapacity(32)
    for byte in digest {
      chars.append(hexDigits[Int(byte >> 4)])
      chars.append(hexDigits[Int(byte & 0x0F)])
    }
    return String(decoding: chars, as: UTF8.self)
  }
}

extension PureArchiveEncoder {
  private static func validateTarPath(
    _ rawPath: String,
    isDirectory: Bool
  ) throws(PackageError) -> String {
    guard !rawPath.isEmpty else {
      throw .invalidPath(field: "tar entry", path: rawPath, reason: "must not be empty")
    }
    guard !rawPath.hasPrefix("/") else {
      throw .invalidPath(
        field: "tar entry",
        path: rawPath,
        reason: "must be relative and must not start with '/'"
      )
    }
    if !isDirectory && rawPath.hasSuffix("/") {
      throw .invalidPath(
        field: "tar entry",
        path: rawPath,
        reason: "non-directory tar entry must not end with '/'"
      )
    }
    for byte in rawPath.utf8 where byte < 0x20 || byte == 0x7F {
      throw .invalidPath(
        field: "tar entry",
        path: rawPath,
        reason: "must not contain NUL bytes or control characters"
      )
    }
    for segment in rawPath.split(separator: "/") where segment == ".." {
      throw .invalidPath(
        field: "tar entry",
        path: rawPath,
        reason: "must not contain '..' path traversal segments"
      )
    }
    if isDirectory && !rawPath.hasSuffix("/") {
      return rawPath + "/"
    }
    return rawPath
  }

  private static func canonicalTarDeduplicationKey(_ path: String) -> String {
    var key = path
    while key.hasPrefix("./") {
      key = String(key.dropFirst(2))
    }
    while key.hasSuffix("/") {
      key.removeLast()
    }
    return key == "." ? "" : key
  }

  private static func splitUstarPath(
    _ path: String
  ) throws(PackageError) -> (prefix: [UInt8], name: [UInt8]) {
    let bytes = Array(path.utf8)
    if bytes.count <= 100 {
      return ([], bytes)
    }
    var splitIdx: Int?
    for idx in 0..<bytes.count where bytes[idx] == 0x2F {
      let prefixLen = idx
      let nameLen = bytes.count - idx - 1
      if prefixLen > 0 && prefixLen <= 155 && nameLen > 0 && nameLen <= 100 {
        splitIdx = idx
      }
    }
    guard let splitIdx else {
      throw .invalidPath(
        field: "tar entry",
        path: path,
        reason: "exceeds POSIX ustar path length limits (155 prefix + 100 name)"
      )
    }
    return (Array(bytes[..<splitIdx]), Array(bytes[(splitIdx + 1)...]))
  }

  private static func makeUstarHeader(
    name: [UInt8],
    prefix: [UInt8],
    mode: UInt32,
    size: UInt64,
    mtime: UInt64,
    isDirectory: Bool
  ) throws(PackageError) -> [UInt8] {
    try Self.validateUstarLimits(size: size, mtime: mtime)
    var header = [UInt8](repeating: 0, count: 512)
    Self.copyBytes(name, into: &header, offset: 0, maxLength: 100)
    Self.writeOctal(UInt64(mode & 0o7777), into: &header, offset: 100, length: 8)
    Self.writeOctal(0, into: &header, offset: 108, length: 8)
    Self.writeOctal(0, into: &header, offset: 116, length: 8)
    Self.writeOctal(size, into: &header, offset: 124, length: 12)
    Self.writeOctal(mtime, into: &header, offset: 136, length: 12)
    for i in 148..<156 {
      header[i] = 0x20
    }
    header[156] = isDirectory ? 0x35 : 0x30
    Self.copyBytes(Array("ustar".utf8), into: &header, offset: 257, maxLength: 6)
    header[263] = 0x30
    header[264] = 0x30
    Self.copyBytes(Array("root".utf8), into: &header, offset: 265, maxLength: 32)
    Self.copyBytes(Array("root".utf8), into: &header, offset: 297, maxLength: 32)
    Self.writeOctal(0, into: &header, offset: 329, length: 8)
    Self.writeOctal(0, into: &header, offset: 337, length: 8)
    Self.copyBytes(prefix, into: &header, offset: 345, maxLength: 155)

    var checksum: UInt64 = 0
    for byte in header {
      checksum += UInt64(byte)
    }
    Self.writeOctal(checksum, into: &header, offset: 148, length: 7)
    header[155] = 0x20
    return header
  }

  private static func makeARHeader(_ member: PureARMember) throws(PackageError) -> [UInt8] {
    let nameBytes = Array(member.name.utf8)
    guard !nameBytes.isEmpty && nameBytes.count <= 16 else {
      throw .invalidPath(
        field: "ar member",
        path: member.name,
        reason: "must be 1..16 ASCII bytes"
      )
    }
    for byte in nameBytes where byte <= 0x20 || byte >= 0x7F || byte == 0x2F {
      throw .invalidPath(
        field: "ar member",
        path: member.name,
        reason: "must contain only printable non-whitespace ASCII without '/'"
      )
    }
    guard UInt64(member.data.count) <= Self.maxARSize else {
      throw .invalidConfiguration(
        "AR member '\(member.name)' size \(member.data.count) exceeds maximum (\(Self.maxARSize))"
      )
    }
    guard member.mtime <= Self.maxARMTime else {
      throw .invalidConfiguration(
        "AR member '\(member.name)' mtime \(member.mtime) exceeds maximum (\(Self.maxARMTime))"
      )
    }
    guard member.mode <= Self.maxARMode else {
      throw .invalidConfiguration(
        "AR member '\(member.name)' mode exceeds 8-digit octal maximum"
      )
    }
    var header = [UInt8](repeating: 0x20, count: 60)
    Self.copyBytes(nameBytes, into: &header, offset: 0, maxLength: 16)
    Self.copyBytes(Array(String(member.mtime).utf8), into: &header, offset: 16, maxLength: 12)
    Self.copyBytes(Array("0".utf8), into: &header, offset: 28, maxLength: 6)
    Self.copyBytes(Array("0".utf8), into: &header, offset: 34, maxLength: 6)
    Self.copyBytes(
      Array(String(member.mode, radix: 8).utf8),
      into: &header,
      offset: 40,
      maxLength: 8
    )
    Self.copyBytes(
      Array(String(member.data.count).utf8),
      into: &header,
      offset: 48,
      maxLength: 10
    )
    header[58] = 0x60
    header[59] = 0x0A
    return header
  }

  private static func copyBytes(
    _ source: [UInt8],
    into destination: inout [UInt8],
    offset: Int,
    maxLength: Int
  ) {
    let count = min(source.count, maxLength)
    for i in 0..<count {
      destination[offset + i] = source[i]
    }
  }

  private static func writeOctal(
    _ value: UInt64,
    into buffer: inout [UInt8],
    offset: Int,
    length: Int
  ) {
    let digitCount = length - 1
    var remaining = value
    for i in stride(from: digitCount - 1, through: 0, by: -1) {
      buffer[offset + i] = UInt8(0x30 + (remaining & 7))
      remaining >>= 3
    }
    buffer[offset + digitCount] = 0
  }

  private static func appendUInt16LE(_ value: UInt16, to out: inout [UInt8]) {
    out.append(UInt8(value & 0xFF))
    out.append(UInt8((value >> 8) & 0xFF))
  }

  private static func appendUInt32LE(_ value: UInt32, to out: inout [UInt8]) {
    out.append(UInt8(value & 0xFF))
    out.append(UInt8((value >> 8) & 0xFF))
    out.append(UInt8((value >> 16) & 0xFF))
    out.append(UInt8((value >> 24) & 0xFF))
  }
}

extension PureArchiveEncoder {
  private static let md5Shifts: [UInt32] = [
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
  ]

  private static let md5Constants: [UInt32] = [
    0xd76a_a478, 0xe8c7_b756, 0x2420_70db, 0xc1bd_ceee,
    0xf57c_0faf, 0x4787_c62a, 0xa830_4613, 0xfd46_9501,
    0x6980_98d8, 0x8b44_f7af, 0xffff_5bb1, 0x895c_d7be,
    0x6b90_1122, 0xfd98_7193, 0xa679_438e, 0x49b4_0821,
    0xf61e_2562, 0xc040_b340, 0x265e_5a51, 0xe9b6_c7aa,
    0xd62f_105d, 0x0244_1453, 0xd8a1_e681, 0xe7d3_fbc8,
    0x21e1_cde6, 0xc337_07d6, 0xf4d5_0d87, 0x455a_14ed,
    0xa9e3_e905, 0xfcef_a3f8, 0x676f_02d9, 0x8d2a_4c8a,
    0xfffa_3942, 0x8771_f681, 0x6d9d_6122, 0xfde5_380c,
    0xa4be_ea44, 0x4bde_cfa9, 0xf6bb_4b60, 0xbebf_bc70,
    0x289b_7ec6, 0xeaa1_27fa, 0xd4ef_3085, 0x0488_1d05,
    0xd9d4_d039, 0xe6db_99e5, 0x1fa2_7cf8, 0xc4ac_5665,
    0xf429_2244, 0x432a_ff97, 0xab94_23a7, 0xfc93_a039,
    0x655b_59c3, 0x8f0c_cc92, 0xffef_f47d, 0x8584_5dd1,
    0x6fa8_7e4f, 0xfe2c_e6e0, 0xa301_4314, 0x4e08_11a1,
    0xf753_7e82, 0xbd3a_f235, 0x2ad7_d2bb, 0xeb86_d391,
  ]

  private static func computeMD5(_ input: [UInt8]) -> [UInt8] {
    var message = input
    let bitLength = UInt64(input.count) &* 8
    message.append(0x80)
    while (message.count % 64) != 56 {
      message.append(0x00)
    }
    for shift in stride(from: 0, to: 64, by: 8) {
      message.append(UInt8((bitLength >> shift) & 0xFF))
    }

    var a0: UInt32 = 0x6745_2301
    var b0: UInt32 = 0xefcd_ab89
    var c0: UInt32 = 0x98ba_dcfe
    var d0: UInt32 = 0x1032_5476

    var offset = 0
    while offset < message.count {
      var words = [UInt32](repeating: 0, count: 16)
      for i in 0..<16 {
        let base = offset + i * 4
        words[i] =
          UInt32(message[base])
          | (UInt32(message[base + 1]) << 8)
          | (UInt32(message[base + 2]) << 16)
          | (UInt32(message[base + 3]) << 24)
      }
      var a = a0
      var b = b0
      var c = c0
      var d = d0
      for i in 0..<64 {
        let f: UInt32
        let g: Int
        if i < 16 {
          f = (b & c) | ((~b) & d)
          g = i
        } else if i < 32 {
          f = (d & b) | ((~d) & c)
          g = (5 * i + 1) % 16
        } else if i < 48 {
          f = b ^ c ^ d
          g = (3 * i + 5) % 16
        } else {
          f = c ^ (b | (~d))
          g = (7 * i) % 16
        }
        let temp = d
        d = c
        c = b
        let sum = a &+ f &+ Self.md5Constants[i] &+ words[g]
        let shift = Self.md5Shifts[i]
        let rotated = (sum << shift) | (sum >> (32 - shift))
        b = b &+ rotated
        a = temp
      }
      a0 = a0 &+ a
      b0 = b0 &+ b
      c0 = c0 &+ c
      d0 = d0 &+ d
      offset += 64
    }

    var out: [UInt8] = []
    out.reserveCapacity(16)
    Self.appendUInt32LE(a0, to: &out)
    Self.appendUInt32LE(b0, to: &out)
    Self.appendUInt32LE(c0, to: &out)
    Self.appendUInt32LE(d0, to: &out)
    return out
  }
}
