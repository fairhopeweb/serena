public import SerenaRender

/// Supported encoded image container and vector formats recognized by `ImageDecoder`.
public enum ImageFormat: String, Sendable, Equatable, Hashable {
  case png
  case jpeg
  case webp
  case gif
  case svg
  case unknown
}

/// One decoded frame inside an `AnimatedImage` sequence.
public struct AnimatedImageFrame: Sendable, Equatable {
  public let image: RGBA8Framebuffer
  public let durationMs: Int

  public init(image: RGBA8Framebuffer, durationMs: Int) {
    self.image = image
    self.durationMs = max(durationMs, 0)
  }
}

/// Multi-frame decoded animated image (GIF89a or 1-frame static fallback).
public struct AnimatedImage: Sendable, Equatable {
  public let width: Int
  public let height: Int
  public let frames: [AnimatedImageFrame]
  /// `0` denotes infinite looping; positive values denote a finite repeat count.
  public let loopCount: Int

  public init(width: Int, height: Int, frames: [AnimatedImageFrame], loopCount: Int = 0) {
    self.width = width
    self.height = height
    self.frames = frames
    self.loopCount = max(loopCount, 0)
  }
}

/// Content-addressed image identity combining a 128-bit FNV-1a digest of encoded bytes
/// with optional target rasterization dimensions (used for vector formats like SVG).
@frozen
public struct ImageKey: BitwiseCopyable, Sendable, Hashable, Equatable {
  package let lo: UInt64
  package let hi: UInt64
  package let targetWidth: Int
  package let targetHeight: Int

  package init(lo: UInt64, hi: UInt64, targetWidth: Int = 0, targetHeight: Int = 0) {
    self.lo = lo
    self.hi = hi
    self.targetWidth = targetWidth
    self.targetHeight = targetHeight
  }

  /// Computes a deterministic 128-bit FNV-1a content hash for `bytes` and target size.
  public static func from(
    bytes: [UInt8],
    targetWidth: Int = 0,
    targetHeight: Int = 0
  ) -> ImageKey {
    var hi: UInt64 = 0x6C62_272E_07BB_0142
    var lo: UInt64 = 0x62B8_2175_6295_C58D
    for byte in bytes {
      lo ^= UInt64(byte)
      let (pHi, pLo) = lo.multipliedFullWidth(by: 0x13B)
      hi = pHi &+ (hi &* 0x13B) &+ (lo &<< 24)
      lo = pLo
    }
    return Self(
      lo: lo,
      hi: hi,
      targetWidth: max(targetWidth, 0),
      targetHeight: max(targetHeight, 0)
    )
  }
}

/// Typed decoding errors thrown by `ImageDecoder`, codecs, and `ImageCache`.
public enum ImageError: Error, Sendable, Equatable {
  case emptyInput
  case unsupportedFormat
  case invalidHeader(String)
  case corruptData(String)
  case dimensionsTooLarge(width: Int, height: Int)
  case unsupportedFeature(String)
}

/// Format detection and unified entry point for all pure-Swift `SerenaImage` decoders.
public enum ImageDecoder {
  package static let maxDimension = 16_384
  package static let maxPixels = 64_000_000

  private static let pngMagic: InlineArray<8, UInt8> = [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  ]

  /// Identifies the image format from magic bytes or leading XML/SVG markup.
  public static func detectFormat(_ bytes: [UInt8]) -> ImageFormat {
    detectFormat(bytes.span)
  }

  /// Zero-copy `Span<UInt8>` format detection from magic bytes or leading XML/SVG markup.
  package static func detectFormat(_ bytes: Span<UInt8>) -> ImageFormat {
    guard !bytes.isEmpty else { return .unknown }
    if bytes.count >= 8 && matchesPNGMagic(bytes) {
      return .png
    }
    if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
      return .jpeg
    }
    if bytes.count >= 12
      && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
      && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50
    {
      return .webp
    }
    if bytes.count >= 6
      && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38
      && (bytes[4] == 0x37 || bytes[4] == 0x39) && bytes[5] == 0x61
    {
      return .gif
    }
    if looksLikeSVG(bytes) {
      return .svg
    }
    return .unknown
  }

  /// Decodes PNG, baseline/progressive JPEG, lossless/lossy WebP, GIF (first
  /// frame), or vector SVG into an `RGBA8Framebuffer`. When `targetColorSpace` is non-nil and an
  /// embedded ICC/cHRM/gAMA color profile is present, converts pixels into `targetColorSpace`.
  public static func decode(
    _ bytes: [UInt8],
    targetSize: (width: Int, height: Int)? = nil,
    targetColorSpace: ColorSpaceProfile? = nil
  ) throws(ImageError) -> RGBA8Framebuffer {
    guard !bytes.isEmpty else { throw .emptyInput }
    if let size = targetSize {
      try validateDimensions(width: size.width, height: size.height)
    }
    let decoded: RGBA8Framebuffer
    switch detectFormat(bytes) {
    case .png:
      decoded = try decodePNG(bytes)
    case .jpeg:
      decoded = try JPEGDecoder.decode(bytes)
    case .webp:
      decoded = try WebPDecoder.decode(bytes)
    case .gif:
      decoded = try GIFDecoder.decode(bytes)
    case .svg:
      decoded = try SVGRasterizer.rasterize(bytes, targetSize: targetSize)
    case .unknown:
      throw .unsupportedFormat
    }
    if let target = targetColorSpace,
      let embedded = try? ICCProfileParser.extract(from: bytes)
    {
      return ColorGamutConverter.convert(decoded, from: embedded, to: target)
    }
    return decoded
  }

  /// Decodes animated GIF89a, or wraps any supported static image format into a 1-frame
  /// `AnimatedImage`.
  public static func decodeAnimated(
    _ bytes: [UInt8],
    targetSize: (width: Int, height: Int)? = nil
  ) throws(ImageError) -> AnimatedImage {
    guard !bytes.isEmpty else { throw .emptyInput }
    if let size = targetSize {
      try validateDimensions(width: size.width, height: size.height)
    }
    switch detectFormat(bytes) {
    case .gif:
      return try GIFDecoder.decodeAnimated(bytes)
    case .png, .jpeg, .webp, .svg:
      let fb = try decode(bytes, targetSize: targetSize)
      return AnimatedImage(
        width: fb.width,
        height: fb.height,
        frames: [AnimatedImageFrame(image: fb, durationMs: 0)],
        loopCount: 1
      )
    case .unknown:
      throw .unsupportedFormat
    }
  }

  internal static func validateDimensions(width: Int, height: Int) throws(ImageError) {
    guard width > 0 && height > 0 else {
      throw .invalidHeader("Image dimensions must be positive")
    }
    if width > maxDimension || height > maxDimension {
      throw .dimensionsTooLarge(width: width, height: height)
    }
    let (pixels, overflowPixels) = width.multipliedReportingOverflow(by: height)
    let (_, overflowBytes) = pixels.multipliedReportingOverflow(by: 4)
    if overflowPixels || overflowBytes || pixels > maxPixels {
      throw .dimensionsTooLarge(width: width, height: height)
    }
  }

  private static func decodePNG(_ bytes: [UInt8]) throws(ImageError) -> RGBA8Framebuffer {
    // Pre-check IHDR dimensions before inflating so oversized PNGs fail with dimensionsTooLarge.
    if bytes.count >= 24
      && bytes[12] == 0x49 && bytes[13] == 0x48 && bytes[14] == 0x44 && bytes[15] == 0x52
    {
      let rawW = readUInt32BE(bytes, at: 16)
      let rawH = readUInt32BE(bytes, at: 20)
      if rawW == 0 || rawH == 0 {
        throw .invalidHeader("PNG dimensions must be positive")
      }
      if rawW > UInt32(maxDimension) || rawH > UInt32(maxDimension) {
        let clampedW = Int(min(rawW, UInt32(Int32.max)))
        let clampedH = Int(min(rawH, UInt32(Int32.max)))
        throw .dimensionsTooLarge(width: clampedW, height: clampedH)
      }
      try validateDimensions(width: Int(rawW), height: Int(rawH))
    }
    do {
      return try PNGCodec.decode(bytes)
    } catch let error {
      throw mapPNGError(error)
    }
  }

  internal static func mapPNGError(_ error: PNGError) -> ImageError {
    switch error {
    case .invalidSignature:
      return .invalidHeader("Invalid PNG signature")
    case .missingIHDR:
      return .invalidHeader("Missing PNG IHDR chunk")
    case .invalidIHDR:
      return .invalidHeader("Invalid PNG IHDR chunk")
    case .missingPLTE:
      return .corruptData("Missing PNG PLTE palette chunk")
    case .invalidPLTE:
      return .corruptData("Invalid PNG PLTE palette chunk")
    case .invalidTRNS:
      return .corruptData("Invalid PNG tRNS transparency chunk")
    case .invalidPaletteIndex(let index):
      return .corruptData("Out-of-range PNG palette index \(index)")
    case .unsupportedFormat:
      return .unsupportedFeature("Unsupported PNG color type or bit depth")
    case .truncatedChunk:
      return .corruptData("Truncated PNG chunk")
    case .invalidCRC(let chunkType):
      return .corruptData("Invalid PNG CRC in \(chunkType)")
    case .missingIDAT:
      return .corruptData("Missing PNG IDAT chunk")
    case .missingIEND:
      return .corruptData("Missing PNG IEND chunk")
    case .invalidIEND:
      return .corruptData("Invalid PNG IEND chunk")
    case .invalidZlibHeader:
      return .corruptData("Invalid PNG zlib header")
    case .invalidDeflateStream:
      return .corruptData("Invalid PNG DEFLATE stream")
    case .adler32Mismatch:
      return .corruptData("PNG Adler-32 checksum mismatch")
    case .invalidFilterType(let filter):
      return .unsupportedFeature("Unsupported PNG filter type \(filter)")
    }
  }

  /// Single-sourced zero-copy SVG markup detector shared across Serena modules.
  package static func looksLikeSVG(_ bytes: Span<UInt8>) -> Bool {
    var index = 0
    if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
      index = 3
    }
    while index < bytes.count && isASCIIWhitespace(bytes[index]) {
      index += 1
    }
    guard index < bytes.count && bytes[index] == 0x3C else { return false }
    if matchesSVGTag(bytes, at: index) {
      return true
    }
    let hasXMLPreamble =
      matchesASCIIInsensitive(bytes, at: index, "<?xml")
      || matchesASCIIInsensitive(bytes, at: index, "<!doctype")
      || matchesASCIIInsensitive(bytes, at: index, "<!--")
    guard hasXMLPreamble else { return false }
    let limit = min(bytes.count, index + 4_096)
    var scan = index + 1
    while scan + 4 <= limit {
      if bytes[scan] == 0x3C && matchesSVGTag(bytes, at: scan) {
        return true
      }
      scan += 1
    }
    return false
  }

  /// Convenience array overload forwarding to the zero-copy `Span<UInt8>` SVG detector.
  package static func looksLikeSVG(_ bytes: [UInt8]) -> Bool {
    looksLikeSVG(bytes.span)
  }

  private static func matchesSVGTag(_ bytes: Span<UInt8>, at offset: Int) -> Bool {
    guard matchesASCIIInsensitive(bytes, at: offset, "<svg") else { return false }
    let after = offset + 4
    if after >= bytes.count { return false }
    let next = bytes[after]
    return isASCIIWhitespace(next) || next == 0x3E || next == 0x2F
  }

  private static func matchesPNGMagic(_ bytes: Span<UInt8>) -> Bool {
    for i in 0..<8 {
      if bytes[i] != pngMagic[i] { return false }
    }
    return true
  }

  private static func matchesASCIIInsensitive(
    _ bytes: Span<UInt8>,
    at offset: Int,
    _ lowerASCII: String
  ) -> Bool {
    let utf8 = lowerASCII.utf8
    guard offset + utf8.count <= bytes.count else { return false }
    var i = 0
    for expected in utf8 {
      let b = bytes[offset + i]
      let lowered = (b >= 0x41 && b <= 0x5A) ? (b + 32) : b
      if lowered != expected { return false }
      i += 1
    }
    return true
  }

  private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
  }

  private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24)
      | (UInt32(bytes[offset + 1]) << 16)
      | (UInt32(bytes[offset + 2]) << 8)
      | UInt32(bytes[offset + 3])
  }
}
