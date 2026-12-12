private import SerenaImage
package import SerenaRender

/// Pure-Swift multi-resolution application icon synthesizer, resampler, and `.icns`/PNG encoder.
package enum PackageIconSynthesizer {
  /// Four-byte Apple `.icns` container signature (`"icns"`).
  package static let icnsMagic: [UInt8] = [0x69, 0x63, 0x6E, 0x73]

  /// Maximum encoded icon input size accepted (32 MiB).
  package static let maxIconInputBytes: Int = 32 * 1_024 * 1_024

  /// Maximum target output icon dimension (4096 px).
  package static let maxIconDimension: Int = 4_096

  /// Canonical Apple `.icns` PNG chunk layout covering 16px through 1024px (`@1x` and `@2x`).
  package static let icnsChunkSpec: [(fourCC: String, size: Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1_024),
    ("ic11", 32),
    ("ic12", 64),
    ("ic13", 256),
    ("ic14", 512),
  ]

  private static let metadataFourCCs: Set<String> = [
    "TOC ",
    "icnV",
    "info",
    "name",
  ]

  /// Returns `true` when `bytes` is a structurally valid Apple `.icns` container with image data.
  package static func isValidICNS(_ bytes: [UInt8]) -> Bool {
    Self.extractICNSChunks(bytes) != nil
  }

  /// Parses an Apple `.icns` container into `(fourCC, payload)` chunks, returning `nil` if
  /// malformed, empty, or metadata-only.
  package static func extractICNSChunks(
    _ bytes: [UInt8]
  ) -> [(fourCC: String, payload: [UInt8])]? {
    guard bytes.count >= 16 && bytes.count <= Self.maxIconInputBytes else { return nil }
    guard
      bytes[0] == Self.icnsMagic[0]
        && bytes[1] == Self.icnsMagic[1]
        && bytes[2] == Self.icnsMagic[2]
        && bytes[3] == Self.icnsMagic[3]
    else {
      return nil
    }
    guard let declaredLength = Int(exactly: Self.readUInt32BE(bytes, at: 4)),
      declaredLength == bytes.count
    else {
      return nil
    }

    var chunks: [(fourCC: String, payload: [UInt8])] = []
    var hasImageChunk = false
    var offset = 8
    while offset < bytes.count {
      guard bytes.count - offset >= 8 else { return nil }
      for i in 0..<4 {
        let b = bytes[offset + i]
        guard b >= 0x20 && b <= 0x7E else { return nil }
      }
      let fourCC = String(decoding: bytes[offset..<(offset + 4)], as: UTF8.self)
      let rawChunkLength = Self.readUInt32BE(bytes, at: offset + 4)
      guard rawChunkLength > 8, let chunkLength = Int(exactly: rawChunkLength) else {
        return nil
      }
      let (nextOffset, overflow) = offset.addingReportingOverflow(chunkLength)
      guard !overflow && nextOffset <= bytes.count else { return nil }
      let payload = Array(bytes[(offset + 8)..<nextOffset])
      chunks.append((fourCC: fourCC, payload: payload))
      if !Self.metadataFourCCs.contains(fourCC) {
        hasImageChunk = true
      }
      offset = nextOffset
    }
    return hasImageChunk ? chunks : nil
  }

  /// Synthesizes Serena's default procedural diamond-sparkle icon on a rounded squircle gradient.
  package static func synthesizeDefaultIcon(size: Int = 1_024) -> RGBA8Framebuffer {
    let clampedSize = min(max(size, 1), Self.maxIconDimension)
    var out = [UInt8](repeating: 0, count: clampedSize * clampedSize * 4)
    let invSize = 1.0 / Float(clampedSize)
    let aaWidth = max(invSize * 1.5, 0.002)

    for y in 0..<clampedSize {
      let ny = ((Float(y) + 0.5) * invSize) * 2.0 - 1.0
      let rowOffset = y * clampedSize * 4
      for x in 0..<clampedSize {
        let nx = ((Float(x) + 0.5) * invSize) * 2.0 - 1.0
        let pixel = Self.shadeDefaultIconPixel(nx: nx, ny: ny, aaWidth: aaWidth)
        let o = rowOffset + x * 4
        out[o] = pixel.r
        out[o + 1] = pixel.g
        out[o + 2] = pixel.b
        out[o + 3] = pixel.a
      }
    }
    return RGBA8Framebuffer(width: clampedSize, height: clampedSize, bytes: out)
  }

  /// Resamples `source` directly into an aspect-preserving centered subrect inside a
  /// `size × size` square framebuffer using premultiplied linear light without allocating an
  /// oversized intermediate square canvas.
  package static func resample(
    _ source: RGBA8Framebuffer,
    toSquare size: Int
  ) -> RGBA8Framebuffer {
    let targetSize = min(max(size, 1), Self.maxIconDimension)
    guard source.width > 0 && source.height > 0 else {
      return RGBA8Framebuffer(width: targetSize, height: targetSize)
    }
    if source.width == targetSize && source.height == targetSize {
      return source
    }

    let (dstW, dstH) = Self.fittedSubrectDimensions(
      srcWidth: source.width,
      srcHeight: source.height,
      targetSize: targetSize
    )
    let linearSrc = Self.decodePremultipliedLinear(source)
    let horiz = Self.resampleHorizontal(
      linearSrc,
      srcWidth: source.width,
      height: source.height,
      dstWidth: dstW
    )
    let fitted = Self.resampleVertical(
      horiz,
      width: dstW,
      srcHeight: source.height,
      dstHeight: dstH
    )
    return Self.blitFittedIntoSquare(fitted, dstW: dstW, dstH: dstH, squareSize: targetSize)
  }

  /// Encodes a complete multi-resolution Apple `.icns` container from `source`.
  package static func encodeICNS(from source: RGBA8Framebuffer) -> [UInt8] {
    var cachedPNGs: [Int: [UInt8]] = [:]
    let descendingSizes = [1_024, 512, 256, 128, 64, 32, 16]
    var previousLevel: RGBA8Framebuffer?

    for targetSize in descendingSizes {
      let level: RGBA8Framebuffer
      if let prev = previousLevel, prev.width == targetSize * 2, prev.height == targetSize * 2 {
        level = Self.downsampleByHalf(prev)
      } else {
        level = Self.resample(source, toSquare: targetSize)
      }
      cachedPNGs[targetSize] = PNGCodec.encode(level, compression: .fixedHuffman)
      previousLevel = level
    }

    var totalBytes = 8
    for spec in Self.icnsChunkSpec {
      if let payload = cachedPNGs[spec.size] {
        totalBytes += 8 + payload.count
      }
    }

    var out: [UInt8] = []
    out.reserveCapacity(totalBytes)
    out.append(contentsOf: Self.icnsMagic)
    Self.appendUInt32BE(UInt32(totalBytes), to: &out)

    for spec in Self.icnsChunkSpec {
      guard let payload = cachedPNGs[spec.size] else { continue }
      out.append(contentsOf: spec.fourCC.utf8)
      Self.appendUInt32BE(UInt32(8 + payload.count), to: &out)
      out.append(contentsOf: payload)
    }
    return out
  }

  /// Encodes a square FreeDesktop PNG icon (default `256 × 256`) from `source`.
  package static func encodeFreeDesktopPNG(
    from source: RGBA8Framebuffer,
    size: Int = 256
  ) -> [UInt8] {
    let clampedSize = min(max(size, 1), Self.maxIconDimension)
    let resized = Self.resample(source, toSquare: clampedSize)
    return PNGCodec.encode(resized, compression: .fixedHuffman)
  }

  /// Builds an Apple `.icns` container from raw `.icns`, `.png`, `.jpg`, `.webp`, or `.svg` bytes.
  package static func encodeICNS(
    fromEncodedImage bytes: [UInt8],
    sourcePath: String = "<memory>"
  ) throws(PackageError) -> [UInt8] {
    try Self.validateEncodedInputBytes(bytes, sourcePath: sourcePath)
    if Self.hasICNSMagic(bytes) {
      guard Self.isValidICNS(bytes) else {
        throw .invalidIcon(path: sourcePath, reason: "corrupt or degenerate .icns container")
      }
      return bytes
    }
    let decoded = try Self.decodeImageBytes(bytes, targetSize: 1_024, sourcePath: sourcePath)
    return Self.encodeICNS(from: decoded)
  }

  /// Builds a square FreeDesktop PNG from raw `.icns`, `.png`, `.jpg`, `.webp`, or `.svg` bytes.
  package static func encodeFreeDesktopPNG(
    fromEncodedImage bytes: [UInt8],
    size: Int = 256,
    sourcePath: String = "<memory>"
  ) throws(PackageError) -> [UInt8] {
    let targetSize = min(max(size, 1), Self.maxIconDimension)
    try Self.validateEncodedInputBytes(bytes, sourcePath: sourcePath)
    if Self.hasICNSMagic(bytes) {
      let decoded = try Self.decodeLargestPNGFromICNS(bytes, sourcePath: sourcePath)
      return Self.encodeFreeDesktopPNG(from: decoded, size: targetSize)
    }
    let decoded = try Self.decodeImageBytes(bytes, targetSize: targetSize, sourcePath: sourcePath)
    return Self.encodeFreeDesktopPNG(from: decoded, size: targetSize)
  }

  /// Loads `iconPath` (or synthesizes Serena's default 1024px Retina icon when `nil`) into `.icns`.
  package static func loadOrSynthesizeICNS(iconPath: String?) throws(PackageError) -> [UInt8] {
    guard let iconPath else {
      let base = Self.synthesizeDefaultIcon(size: 1_024)
      return Self.encodeICNS(from: base)
    }
    let bytes = try Self.readBoundedIconFile(at: iconPath)
    return try Self.encodeICNS(fromEncodedImage: bytes, sourcePath: iconPath)
  }

  /// Loads `iconPath` (or synthesizes Serena's default icon when `nil`) into a FreeDesktop PNG.
  package static func loadOrSynthesizeFreeDesktopPNG(
    iconPath: String?,
    size: Int = 256
  ) throws(PackageError) -> [UInt8] {
    let targetSize = min(max(size, 1), Self.maxIconDimension)
    guard let iconPath else {
      let base = Self.synthesizeDefaultIcon(size: targetSize)
      return PNGCodec.encode(base, compression: .fixedHuffman)
    }
    let bytes = try Self.readBoundedIconFile(at: iconPath)
    return try Self.encodeFreeDesktopPNG(
      fromEncodedImage: bytes,
      size: targetSize,
      sourcePath: iconPath
    )
  }
}

extension PackageIconSynthesizer {
  internal static func validateEncodedInputBytes(
    _ bytes: [UInt8],
    sourcePath: String
  ) throws(PackageError) {
    guard !bytes.isEmpty else {
      throw .invalidIcon(path: sourcePath, reason: "icon file is empty")
    }
    guard bytes.count <= Self.maxIconInputBytes else {
      throw .invalidIcon(
        path: sourcePath,
        reason: "icon exceeds maximum allowed size (\(Self.maxIconInputBytes) bytes)"
      )
    }
  }

  internal static func readBoundedIconFile(at path: String) throws(PackageError) -> [UInt8] {
    let size = PackageFileSystem.fileSize(at: path)
    guard size <= Int64(Self.maxIconInputBytes) else {
      throw .invalidIcon(
        path: path,
        reason: "icon exceeds maximum allowed size (\(Self.maxIconInputBytes) bytes)"
      )
    }
    return try PackageFileSystem.readBytes(at: path)
  }

  internal static func hasICNSMagic(_ bytes: [UInt8]) -> Bool {
    bytes.count >= 4
      && bytes[0] == Self.icnsMagic[0]
      && bytes[1] == Self.icnsMagic[1]
      && bytes[2] == Self.icnsMagic[2]
      && bytes[3] == Self.icnsMagic[3]
  }

  internal static func decodeImageBytes(
    _ bytes: [UInt8],
    targetSize: Int,
    sourcePath: String
  ) throws(PackageError) -> RGBA8Framebuffer {
    do {
      return try ImageDecoder.decode(bytes, targetSize: (width: targetSize, height: targetSize))
    } catch {
      throw .invalidIcon(path: sourcePath, reason: String(describing: error))
    }
  }

  internal static func decodeLargestPNGFromICNS(
    _ bytes: [UInt8],
    sourcePath: String
  ) throws(PackageError) -> RGBA8Framebuffer {
    guard let chunks = Self.extractICNSChunks(bytes) else {
      throw .invalidIcon(path: sourcePath, reason: "corrupt or degenerate .icns container")
    }
    var best: RGBA8Framebuffer?
    for chunk in chunks {
      guard ImageDecoder.detectFormat(chunk.payload) == .png else { continue }
      if let decoded = try? ImageDecoder.decode(chunk.payload) {
        if let current = best {
          if decoded.width > current.width {
            best = decoded
          }
        } else {
          best = decoded
        }
      }
    }
    guard let selected = best else {
      throw .invalidIcon(
        path: sourcePath,
        reason: ".icns container does not contain a valid decodable PNG chunk"
      )
    }
    return selected
  }

  private static func appendUInt32BE(_ value: UInt32, to out: inout [UInt8]) {
    out.append(UInt8((value >> 24) & 0xFF))
    out.append(UInt8((value >> 16) & 0xFF))
    out.append(UInt8((value >> 8) & 0xFF))
    out.append(UInt8(value & 0xFF))
  }

  private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24)
      | (UInt32(bytes[offset + 1]) << 16)
      | (UInt32(bytes[offset + 2]) << 8)
      | UInt32(bytes[offset + 3])
  }
}
