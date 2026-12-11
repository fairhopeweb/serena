private import SerenaImage
package import SerenaRender

/// Decoded single entry inside a Windows `.ico` container.
package struct ICOEntry: Sendable, Equatable {
  package let width: Int
  package let height: Int
  package let payload: [UInt8]

  package init(width: Int, height: Int, payload: [UInt8]) {
    self.width = width
    self.height = height
    self.payload = payload
  }
}

/// Complete FreeDesktop `hicolor` icon pyramid (`16..512` PNGs plus optional scalable SVG source).
package struct FreeDesktopIconPyramid: Sendable, Equatable {
  package let pngBySize: [Int: [UInt8]]
  package let svgBytes: [UInt8]?

  package init(pngBySize: [Int: [UInt8]], svgBytes: [UInt8]? = nil) {
    self.pngBySize = pngBySize
    self.svgBytes = svgBytes
  }
}

extension PackageIconSynthesizer {
  /// Standard Windows `.ico` pixel sizes (`16` through `256`).
  package static let icoSizes: [Int] = [16, 32, 48, 64, 128, 256]

  /// Standard FreeDesktop `hicolor` icon sizes (`16` through `512`).
  package static let freeDesktopIconSizes: [Int] = [16, 32, 48, 64, 128, 256, 512]

  /// Returns `true` when `bytes` is a structurally valid Windows `.ico` container with
  /// non-overlapping bounded image entries (without allocating image payloads).
  package static func isValidICO(_ bytes: [UInt8]) -> Bool {
    Self.parseICODirectory(bytes) != nil
  }

  /// Parses a Windows `.ico` container into its embedded image entries, returning `nil` when
  /// malformed, empty, truncated, or containing overlapping entry ranges.
  package static func extractICOEntries(_ bytes: [UInt8]) -> [ICOEntry]? {
    guard let directory = Self.parseICODirectory(bytes) else { return nil }
    var entries: [ICOEntry] = []
    entries.reserveCapacity(directory.count)
    for item in directory {
      let payload = Array(bytes[item.offset..<(item.offset + item.byteCount)])
      entries.append(ICOEntry(width: item.width, height: item.height, payload: payload))
    }
    return entries
  }

  private static func parseICODirectory(
    _ bytes: [UInt8]
  ) -> [(width: Int, height: Int, offset: Int, byteCount: Int)]? {
    guard bytes.count >= 22 && bytes.count <= Self.maxIconInputBytes else { return nil }
    let reserved = Self.readUInt16LE(bytes, at: 0)
    let type = Self.readUInt16LE(bytes, at: 2)
    let count = Int(Self.readUInt16LE(bytes, at: 4))
    guard reserved == 0 && type == 1 && count > 0 else { return nil }

    let (dirBytes, dirOverflow) = count.multipliedReportingOverflow(by: 16)
    guard !dirOverflow else { return nil }
    let (headerEnd, headerOverflow) = dirBytes.addingReportingOverflow(6)
    guard !headerOverflow && headerEnd <= bytes.count else { return nil }
    let maxPayloadRegion = bytes.count - headerEnd

    var items: [(width: Int, height: Int, offset: Int, byteCount: Int)] = []
    var ranges: [(start: Int, end: Int)] = []
    items.reserveCapacity(count)
    ranges.reserveCapacity(count)
    var totalPayloadBytes = 0

    for idx in 0..<count {
      let base = 6 + idx * 16
      let width = bytes[base] == 0 ? 256 : Int(bytes[base])
      let height = bytes[base + 1] == 0 ? 256 : Int(bytes[base + 1])
      guard
        let byteCount = Int(exactly: Self.readUInt32LE(bytes, at: base + 8)),
        let offset = Int(exactly: Self.readUInt32LE(bytes, at: base + 12)),
        byteCount > 0 && offset >= headerEnd
      else {
        return nil
      }
      let (end, endOverflow) = offset.addingReportingOverflow(byteCount)
      guard !endOverflow && end <= bytes.count else { return nil }
      let (nextTotal, totalOverflow) = totalPayloadBytes.addingReportingOverflow(byteCount)
      guard !totalOverflow && nextTotal <= maxPayloadRegion else { return nil }
      totalPayloadBytes = nextTotal
      items.append((width: width, height: height, offset: offset, byteCount: byteCount))
      ranges.append((start: offset, end: end))
    }

    ranges.sort { lhs, rhs in
      lhs.start != rhs.start ? lhs.start < rhs.start : lhs.end < rhs.end
    }
    for idx in 1..<ranges.count where ranges[idx - 1].end > ranges[idx].start {
      return nil
    }
    return items
  }

  /// Encodes a pure-Swift multi-resolution Windows `.ico` container embedding RGBA8 PNG payloads
  /// for `16, 32, 48, 64, 128, 256` px.
  package static func synthesizeICO(from source: RGBA8Framebuffer) -> [UInt8] {
    var pngBySize: [Int: [UInt8]] = [:]
    let powerOfTwoSizes = [256, 128, 64, 32, 16]
    var previousLevel: RGBA8Framebuffer?

    for targetSize in powerOfTwoSizes {
      let level: RGBA8Framebuffer
      if let prev = previousLevel, prev.width == targetSize * 2, prev.height == targetSize * 2 {
        level = Self.downsampleByHalf(prev)
      } else {
        level = Self.resample(source, toSquare: targetSize)
      }
      pngBySize[targetSize] = PNGCodec.encode(level, compression: .fixedHuffman)
      previousLevel = level
    }
    let level48 = Self.resample(source, toSquare: 48)
    pngBySize[48] = PNGCodec.encode(level48, compression: .fixedHuffman)

    let orderedEntries: [(size: Int, png: [UInt8])] = Self.icoSizes.compactMap { size in
      guard let png = pngBySize[size] else { return nil }
      return (size, png)
    }

    let headerBytes = 6 + orderedEntries.count * 16
    let payloadBytes = orderedEntries.reduce(0) { $0 + $1.png.count }
    var out: [UInt8] = []
    out.reserveCapacity(headerBytes + payloadBytes)

    // ICONDIR (6 bytes)
    Self.appendUInt16LE(0, to: &out)
    Self.appendUInt16LE(1, to: &out)
    Self.appendUInt16LE(UInt16(orderedEntries.count), to: &out)

    // ICONDIRENTRY table (16 bytes per entry)
    var currentOffset = UInt32(headerBytes)
    for entry in orderedEntries {
      let dimByte: UInt8 = entry.size >= 256 ? 0 : UInt8(entry.size)
      out.append(dimByte)  // bWidth
      out.append(dimByte)  // bHeight
      out.append(0)  // bColorCount
      out.append(0)  // bReserved
      Self.appendUInt16LE(1, to: &out)  // wPlanes
      Self.appendUInt16LE(32, to: &out)  // wBitCount (RGBA8)
      Self.appendUInt32LE(UInt32(entry.png.count), to: &out)  // dwBytesInRes
      Self.appendUInt32LE(currentOffset, to: &out)  // dwImageOffset
      currentOffset += UInt32(entry.png.count)
    }

    for entry in orderedEntries {
      out.append(contentsOf: entry.png)
    }
    return out
  }

  /// Builds a multi-size Windows `.ico` from raw `.ico`, `.icns`, `.png`, `.jpg`, `.webp`,
  /// or `.svg` bytes.
  package static func encodeICO(
    fromEncodedImage bytes: [UInt8],
    sourcePath: String = "<memory>"
  ) throws(PackageError) -> [UInt8] {
    try Self.validateEncodedInputBytes(bytes, sourcePath: sourcePath)
    if Self.isValidICO(bytes) {
      return bytes
    }
    if Self.hasICNSMagic(bytes) {
      let decoded = try Self.decodeLargestPNGFromICNS(bytes, sourcePath: sourcePath)
      return Self.synthesizeICO(from: decoded)
    }
    let decoded = try Self.decodeImageBytes(bytes, targetSize: 256, sourcePath: sourcePath)
    return Self.synthesizeICO(from: decoded)
  }

  /// Loads `iconPath` (or synthesizes Serena's default 256px icon when `nil`) into `.ico`.
  package static func loadOrSynthesizeICO(iconPath: String?) throws(PackageError) -> [UInt8] {
    guard let iconPath else {
      let base = Self.synthesizeDefaultIcon(size: 256)
      return Self.synthesizeICO(from: base)
    }
    let bytes = try Self.readBoundedIconFile(at: iconPath)
    return try Self.encodeICO(fromEncodedImage: bytes, sourcePath: iconPath)
  }

  /// Synthesizes all FreeDesktop `hicolor` PNG sizes (`16, 32, 48, 64, 128, 256, 512`) from
  /// `source`, optionally preserving raw SVG bytes for `scalable/apps/`.
  package static func synthesizeFreeDesktopPyramid(
    from source: RGBA8Framebuffer,
    svgBytes: [UInt8]? = nil
  ) -> FreeDesktopIconPyramid {
    var pngBySize: [Int: [UInt8]] = [:]
    let powerOfTwoSizes = [512, 256, 128, 64, 32, 16]
    var previousLevel: RGBA8Framebuffer?

    for targetSize in powerOfTwoSizes {
      let level: RGBA8Framebuffer
      if let prev = previousLevel, prev.width == targetSize * 2, prev.height == targetSize * 2 {
        level = Self.downsampleByHalf(prev)
      } else {
        level = Self.resample(source, toSquare: targetSize)
      }
      pngBySize[targetSize] = PNGCodec.encode(level, compression: .fixedHuffman)
      previousLevel = level
    }
    let level48 = Self.resample(source, toSquare: 48)
    pngBySize[48] = PNGCodec.encode(level48, compression: .fixedHuffman)
    return FreeDesktopIconPyramid(pngBySize: pngBySize, svgBytes: svgBytes)
  }

  /// Loads `iconPath` (or synthesizes Serena's default 512px icon when `nil`) into a complete
  /// FreeDesktop `hicolor` pyramid (`16..512` PNGs plus `scalable/*.svg` when SVG input is given).
  package static func loadOrSynthesizeFreeDesktopPyramid(
    iconPath: String?
  ) throws(PackageError) -> FreeDesktopIconPyramid {
    guard let iconPath else {
      let base = Self.synthesizeDefaultIcon(size: 512)
      return Self.synthesizeFreeDesktopPyramid(from: base, svgBytes: nil)
    }
    let bytes = try Self.readBoundedIconFile(at: iconPath)
    try Self.validateEncodedInputBytes(bytes, sourcePath: iconPath)
    if Self.hasICNSMagic(bytes) {
      let decoded = try Self.decodeLargestPNGFromICNS(bytes, sourcePath: iconPath)
      return Self.synthesizeFreeDesktopPyramid(from: decoded, svgBytes: nil)
    }
    let isSVG = ImageDecoder.detectFormat(bytes) == .svg
    let decoded = try Self.decodeImageBytes(bytes, targetSize: 512, sourcePath: iconPath)
    return Self.synthesizeFreeDesktopPyramid(from: decoded, svgBytes: isSVG ? bytes : nil)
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

  private static func readUInt16LE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
    UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
  }

  private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | (UInt32(bytes[offset + 1]) << 8)
      | (UInt32(bytes[offset + 2]) << 16)
      | (UInt32(bytes[offset + 3]) << 24)
  }
}
