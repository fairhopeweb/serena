/// Errors thrown when validating or decoding PNG byte streams.
public enum PNGError: Error, Sendable, Equatable {
  case invalidSignature
  case truncatedChunk
  case invalidCRC(chunkType: String)
  case missingIHDR
  case invalidIHDR
  case missingIDAT
  case missingIEND
  case invalidIEND
  case unsupportedFormat
  case invalidZlibHeader
  case invalidDeflateStream
  case adler32Mismatch
  case invalidFilterType(UInt8)
}

/// Decoded PNG header metadata returned by `PNGCodec.validate(_:)`.
public struct PNGMetadata: Sendable, Equatable {
  public let width: Int
  public let height: Int
  public let bitDepth: UInt8
  public let colorType: UInt8
  public let compressionMethod: UInt8
  public let filterMethod: UInt8
  public let interlaceMethod: UInt8
  public let chunkTypes: [String]
  public let adler32: UInt32
}

/// Pure-Swift, zero-dependency RFC 2083 PNG encoder, validator, and decoder for `RGBA8Framebuffer`.
public enum PNGCodec {
  public enum Compression: Sendable, Equatable {
    /// RFC 1951 uncompressed stored DEFLATE blocks.
    case stored
    /// RFC 1951 fixed-Huffman DEFLATE with LZ77 pixel/row back-reference matching.
    case fixedHuffman
  }

  public static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  private static let crcTable: [UInt32] = (0..<256).map { index in
    var c = UInt32(index)
    for _ in 0..<8 {
      c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
    }
    return c
  }

  public static func crc32(_ bytes: [UInt8]) -> UInt32 {
    crc32(bytes[...])
  }

  public static func crc32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in bytes {
      crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
    }
    return crc ^ 0xFFFF_FFFF
  }

  public static func adler32(_ bytes: [UInt8]) -> UInt32 {
    var s1: UInt32 = 1
    var s2: UInt32 = 0
    for byte in bytes {
      s1 = (s1 + UInt32(byte)) % 65_521
      s2 = (s2 + s1) % 65_521
    }
    return (s2 << 16) | s1
  }

  /// Encodes `framebuffer` as a standard RGBA8 PNG (`colorType = 6`, `bitDepth = 8`).
  public static func encode(
    _ framebuffer: RGBA8Framebuffer,
    compression: Compression = .fixedHuffman
  ) -> [UInt8] {
    precondition(
      framebuffer.width > 0 && framebuffer.height > 0
        && framebuffer.width <= 0x7FFF_FFFF && framebuffer.height <= 0x7FFF_FFFF,
      "PNG dimensions must be in 1...0x7FFFFFFF"
    )
    let rowBytes = framebuffer.width * 4
    var raw: [UInt8] = []
    raw.reserveCapacity(framebuffer.height * (rowBytes + 1))
    for y in 0..<framebuffer.height {
      raw.append(0)
      let start = y * rowBytes
      raw.append(contentsOf: framebuffer.bytes[start..<(start + rowBytes)])
    }

    let zlibPayload: [UInt8] =
      switch compression {
      case .stored: DeflateCodec.encodeZlibStored(raw)
      case .fixedHuffman: DeflateCodec.encodeZlibFixedHuffman(raw, rowStride: rowBytes + 1)
      }

    var png: [UInt8] = []
    png.reserveCapacity(8 + 25 + zlibPayload.count + 24)
    png.append(contentsOf: signature)

    var ihdr: [UInt8] = []
    ihdr.reserveCapacity(13)
    appendUInt32BE(UInt32(framebuffer.width), to: &ihdr)
    appendUInt32BE(UInt32(framebuffer.height), to: &ihdr)
    ihdr.append(contentsOf: [8, 6, 0, 0, 0])
    appendChunk(type: [0x49, 0x48, 0x44, 0x52], data: ihdr, to: &png)
    appendChunk(type: [0x49, 0x44, 0x41, 0x54], data: zlibPayload, to: &png)
    appendChunk(type: [0x49, 0x45, 0x4E, 0x44], data: [], to: &png)
    return png
  }

  /// Validates PNG signature, all chunk CRCs, IHDR metadata, zlib header, DEFLATE stream, and Adler32.
  public static func validate(_ bytes: [UInt8]) throws(PNGError) -> PNGMetadata {
    try parseAndInflate(bytes).metadata
  }

  /// Decodes a validated RGBA8 PNG byte stream back into an `RGBA8Framebuffer`.
  public static func decode(_ bytes: [UInt8]) throws(PNGError) -> RGBA8Framebuffer {
    let parsed = try parseAndInflate(bytes)
    let w = parsed.metadata.width
    let h = parsed.metadata.height
    let (stride, ovStride) = w.multipliedReportingOverflow(by: 4)
    let (rowLen, ovRow) = stride.addingReportingOverflow(1)
    let (expectedInflated, ovTotal) = h.multipliedReportingOverflow(by: rowLen)
    let (expectedPixels, ovPixels) = h.multipliedReportingOverflow(by: stride)
    guard !ovStride && !ovRow && !ovTotal && !ovPixels else {
      throw PNGError.invalidIHDR
    }
    guard parsed.inflated.count == expectedInflated else {
      throw PNGError.invalidDeflateStream
    }
    var pixels = [UInt8](repeating: 0, count: expectedPixels)
    for y in 0..<h {
      let rowStart = y * rowLen
      let filter = parsed.inflated[rowStart]
      let dstRow = y * stride
      switch filter {
      case 0:
        for i in 0..<stride {
          pixels[dstRow + i] = parsed.inflated[rowStart + 1 + i]
        }
      case 1:
        for i in 0..<stride {
          let left: UInt8 = i >= 4 ? pixels[dstRow + i - 4] : 0
          pixels[dstRow + i] = parsed.inflated[rowStart + 1 + i] &+ left
        }
      default:
        throw PNGError.invalidFilterType(filter)
      }
    }
    return RGBA8Framebuffer(width: w, height: h, bytes: pixels)
  }

  private static func parseAndInflate(
    _ bytes: [UInt8]
  ) throws(PNGError) -> (metadata: PNGMetadata, inflated: [UInt8]) {
    guard bytes.count >= 8 && Array(bytes[0..<8]) == signature else {
      throw PNGError.invalidSignature
    }
    var offset = 8
    var chunkTypes: [String] = []
    var idatData: [UInt8] = []
    var ihdrData: [UInt8]?
    var sawIEND = false

    while offset < bytes.count {
      guard bytes.count - offset >= 12 else { throw PNGError.truncatedChunk }
      let rawLength = readUInt32BE(bytes, at: offset)
      guard rawLength <= 0x7FFF_FFFF else { throw PNGError.truncatedChunk }
      let length = Int(rawLength)
      let typeStart = offset + 4
      let dataStart = offset + 8
      let (dataEnd, ovEnd) = dataStart.addingReportingOverflow(length)
      let (nextOffset, ovNext) = dataEnd.addingReportingOverflow(4)
      guard !ovEnd && !ovNext && nextOffset <= bytes.count else { throw PNGError.truncatedChunk }

      let typeName = String(decoding: bytes[typeStart..<dataStart], as: UTF8.self)
      let expectedCRC = readUInt32BE(bytes, at: dataEnd)
      guard expectedCRC == crc32(bytes[typeStart..<dataEnd]) else {
        throw PNGError.invalidCRC(chunkType: typeName)
      }

      if chunkTypes.isEmpty && typeName != "IHDR" {
        throw PNGError.invalidIHDR
      }
      chunkTypes.append(typeName)
      if typeName == "IHDR" {
        if ihdrData != nil { throw PNGError.invalidIHDR }
        ihdrData = Array(bytes[dataStart..<dataEnd])
      } else if typeName == "IDAT" {
        idatData.append(contentsOf: bytes[dataStart..<dataEnd])
      } else if typeName == "IEND" {
        guard length == 0 else { throw PNGError.invalidIEND }
        sawIEND = true
        break
      }
      offset = nextOffset
    }

    guard let ihdr = ihdrData else { throw PNGError.missingIHDR }
    guard ihdr.count == 13 else { throw PNGError.invalidIHDR }
    guard !idatData.isEmpty else { throw PNGError.missingIDAT }
    guard sawIEND else { throw PNGError.missingIEND }

    let rawWidth = readUInt32BE(ihdr, at: 0)
    let rawHeight = readUInt32BE(ihdr, at: 4)
    guard rawWidth > 0 && rawHeight > 0 && rawWidth <= 0x7FFF_FFFF && rawHeight <= 0x7FFF_FFFF
    else {
      throw PNGError.invalidIHDR
    }
    let width = Int(rawWidth)
    let height = Int(rawHeight)
    guard ihdr[8] == 8 && ihdr[9] == 6 && ihdr[10] == 0 && ihdr[11] == 0 && ihdr[12] == 0 else {
      throw PNGError.unsupportedFormat
    }
    let (stride, ovStride) = width.multipliedReportingOverflow(by: 4)
    let (rowLen, ovRow) = stride.addingReportingOverflow(1)
    let (expectedInflated, ovTotal) = height.multipliedReportingOverflow(by: rowLen)
    let (_, ovPixels) = height.multipliedReportingOverflow(by: stride)
    guard !ovStride && !ovRow && !ovTotal && !ovPixels else {
      throw PNGError.invalidIHDR
    }

    let (inflated, checksum) = try DeflateCodec.inflateZlib(
      idatData, maxOutputSize: expectedInflated)
    guard inflated.count == expectedInflated else { throw PNGError.invalidDeflateStream }
    let metadata = PNGMetadata(
      width: width, height: height, bitDepth: ihdr[8], colorType: ihdr[9],
      compressionMethod: ihdr[10], filterMethod: ihdr[11], interlaceMethod: ihdr[12],
      chunkTypes: chunkTypes, adler32: checksum
    )
    return (metadata, inflated)
  }

  private static func appendChunk(type: [UInt8], data: [UInt8], to out: inout [UInt8]) {
    appendUInt32BE(UInt32(data.count), to: &out)
    let crcStart = out.count
    out.append(contentsOf: type)
    out.append(contentsOf: data)
    appendUInt32BE(crc32(out[crcStart..<out.count]), to: &out)
  }

  static func appendUInt32BE(_ value: UInt32, to out: inout [UInt8]) {
    out.append(UInt8((value >> 24) & 0xFF))
    out.append(UInt8((value >> 16) & 0xFF))
    out.append(UInt8((value >> 8) & 0xFF))
    out.append(UInt8(value & 0xFF))
  }

  static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24)
      | (UInt32(bytes[offset + 1]) << 16)
      | (UInt32(bytes[offset + 2]) << 8)
      | UInt32(bytes[offset + 3])
  }
}
