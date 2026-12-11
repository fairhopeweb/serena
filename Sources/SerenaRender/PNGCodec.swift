/// Errors thrown when validating or decoding PNG byte streams.
public enum PNGError: Error, Sendable, Equatable {
  case invalidSignature
  case truncatedChunk
  case invalidCRC(chunkType: String)
  case missingIHDR
  case invalidIHDR
  case missingPLTE
  case invalidPLTE
  case invalidTRNS
  case invalidPaletteIndex(UInt8)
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

  private struct ParsedPNG {
    let metadata: PNGMetadata
    let channels: Int
    let rawStride: Int
    let inflated: [UInt8]
    let palette: [UInt8]?
    let transparency: [UInt8]?
  }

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

  /// Validates PNG signature, chunk CRCs, IHDR/PLTE/tRNS metadata, zlib header, DEFLATE stream,
  /// and Adler-32 checksum.
  public static func validate(_ bytes: [UInt8]) throws(PNGError) -> PNGMetadata {
    try parseAndInflate(bytes).metadata
  }

  /// Decodes a validated 8-bit non-interlaced PNG (color types 0, 2, 3, 4, or 6 with all 5
  /// scanline filters and optional `PLTE`/`tRNS` transparency) into an `RGBA8Framebuffer`.
  public static func decode(_ bytes: [UInt8]) throws(PNGError) -> RGBA8Framebuffer {
    let parsed = try parseAndInflate(bytes)
    return try PNGScanlineDecoder.decode(
      metadata: parsed.metadata,
      channels: parsed.channels,
      rawStride: parsed.rawStride,
      inflated: parsed.inflated,
      palette: parsed.palette,
      transparency: parsed.transparency
    )
  }

  private static func parseAndInflate(_ bytes: [UInt8]) throws(PNGError) -> ParsedPNG {
    guard bytes.count >= 8 && Array(bytes[0..<8]) == signature else {
      throw PNGError.invalidSignature
    }
    var offset = 8
    var chunkTypes: [String] = []
    var idatData: [UInt8] = []
    var ihdrData: [UInt8]?
    var plteData: [UInt8]?
    var trnsData: [UInt8]?
    var sawIDAT = false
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
      switch typeName {
      case "IHDR":
        if ihdrData != nil { throw PNGError.invalidIHDR }
        ihdrData = Array(bytes[dataStart..<dataEnd])
      case "PLTE":
        guard
          plteData == nil && !sawIDAT && trnsData == nil
            && length > 0 && length <= 768 && (length % 3) == 0
        else {
          throw PNGError.invalidPLTE
        }
        plteData = Array(bytes[dataStart..<dataEnd])
      case "tRNS":
        guard trnsData == nil && !sawIDAT else { throw PNGError.invalidTRNS }
        trnsData = Array(bytes[dataStart..<dataEnd])
      case "IDAT":
        sawIDAT = true
        idatData.append(contentsOf: bytes[dataStart..<dataEnd])
      case "IEND":
        guard length == 0 else { throw PNGError.invalidIEND }
        sawIEND = true
      default:
        break
      }
      if sawIEND { break }
      offset = nextOffset
    }

    guard let ihdr = ihdrData else { throw PNGError.missingIHDR }
    guard ihdr.count == 13 else { throw PNGError.invalidIHDR }
    guard !idatData.isEmpty else { throw PNGError.missingIDAT }
    guard sawIEND else { throw PNGError.missingIEND }

    return try validateAndInflateChunks(
      ihdr: ihdr,
      chunkTypes: chunkTypes,
      idatData: idatData,
      plteData: plteData,
      trnsData: trnsData
    )
  }

  private static func validateAndInflateChunks(
    ihdr: [UInt8],
    chunkTypes: [String],
    idatData: [UInt8],
    plteData: [UInt8]?,
    trnsData: [UInt8]?
  ) throws(PNGError) -> ParsedPNG {
    let rawWidth = readUInt32BE(ihdr, at: 0)
    let rawHeight = readUInt32BE(ihdr, at: 4)
    guard rawWidth > 0 && rawHeight > 0 && rawWidth <= 0x7FFF_FFFF && rawHeight <= 0x7FFF_FFFF
    else {
      throw PNGError.invalidIHDR
    }
    let width = Int(rawWidth)
    let height = Int(rawHeight)
    let bitDepth = ihdr[8]
    let colorType = ihdr[9]
    let compressionMethod = ihdr[10]
    let filterMethod = ihdr[11]
    let interlaceMethod = ihdr[12]

    guard bitDepth == 8 && compressionMethod == 0 && filterMethod == 0 && interlaceMethod == 0
    else {
      throw PNGError.unsupportedFormat
    }
    let channels = try channelCount(for: colorType)
    try validatePaletteAndTransparency(
      colorType: colorType,
      plteData: plteData,
      trnsData: trnsData
    )

    let (rawStride, ovRawStride) = width.multipliedReportingOverflow(by: channels)
    let (rowLen, ovRow) = rawStride.addingReportingOverflow(1)
    let (expectedInflated, ovTotal) = height.multipliedReportingOverflow(by: rowLen)
    let (rgbaStride, ovRGBAStride) = width.multipliedReportingOverflow(by: 4)
    let (_, ovRGBATotal) = height.multipliedReportingOverflow(by: rgbaStride)
    guard !ovRawStride && !ovRow && !ovTotal && !ovRGBAStride && !ovRGBATotal else {
      throw PNGError.invalidIHDR
    }

    let (inflated, checksum) = try DeflateCodec.inflateZlib(
      idatData,
      maxOutputSize: expectedInflated
    )
    guard inflated.count == expectedInflated else { throw PNGError.invalidDeflateStream }
    let metadata = PNGMetadata(
      width: width,
      height: height,
      bitDepth: bitDepth,
      colorType: colorType,
      compressionMethod: compressionMethod,
      filterMethod: filterMethod,
      interlaceMethod: interlaceMethod,
      chunkTypes: chunkTypes,
      adler32: checksum
    )
    return ParsedPNG(
      metadata: metadata,
      channels: channels,
      rawStride: rawStride,
      inflated: inflated,
      palette: plteData,
      transparency: trnsData
    )
  }

  private static func channelCount(for colorType: UInt8) throws(PNGError) -> Int {
    switch colorType {
    case 0: return 1
    case 2: return 3
    case 3: return 1
    case 4: return 2
    case 6: return 4
    default: throw PNGError.unsupportedFormat
    }
  }

  private static func validatePaletteAndTransparency(
    colorType: UInt8,
    plteData: [UInt8]?,
    trnsData: [UInt8]?
  ) throws(PNGError) {
    switch colorType {
    case 0:
      if plteData != nil { throw PNGError.invalidPLTE }
      if let trns = trnsData, trns.count != 2 { throw PNGError.invalidTRNS }
    case 2:
      if let trns = trnsData, trns.count != 6 { throw PNGError.invalidTRNS }
    case 3:
      guard let plte = plteData else { throw PNGError.missingPLTE }
      let paletteCount = plte.count / 3
      if let trns = trnsData, trns.count > paletteCount { throw PNGError.invalidTRNS }
    case 4:
      if plteData != nil { throw PNGError.invalidPLTE }
      if trnsData != nil { throw PNGError.invalidTRNS }
    case 6:
      if trnsData != nil { throw PNGError.invalidTRNS }
    default:
      throw PNGError.unsupportedFormat
    }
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

private enum PNGScanlineDecoder {
  static func decode(
    metadata: PNGMetadata,
    channels: Int,
    rawStride: Int,
    inflated: [UInt8],
    palette: [UInt8]?,
    transparency: [UInt8]?
  ) throws(PNGError) -> RGBA8Framebuffer {
    let w = metadata.width
    let h = metadata.height
    let rowLen = rawStride + 1
    let bpp = max(1, (channels * Int(metadata.bitDepth) + 7) / 8)
    let rgbaStride = w * 4
    var pixels = [UInt8](repeating: 0, count: h * rgbaStride)
    var prevRow = [UInt8](repeating: 0, count: rawStride)
    var curRow = [UInt8](repeating: 0, count: rawStride)
    let paletteRGBA = buildPaletteRGBA(palette: palette, transparency: transparency)
    let grayTransparent = parseGrayTRNS(transparency, colorType: metadata.colorType)
    let rgbTransparent = parseRGBTRNS(transparency, colorType: metadata.colorType)

    for y in 0..<h {
      let rowStart = y * rowLen
      try unfilterScanline(
        filter: inflated[rowStart],
        source: inflated,
        sourceOffset: rowStart + 1,
        prevRow: prevRow,
        bpp: bpp,
        into: &curRow
      )
      try expandRowToRGBA8(
        curRow: curRow,
        width: w,
        colorType: metadata.colorType,
        paletteRGBA: paletteRGBA,
        grayTransparent: grayTransparent,
        rgbTransparent: rgbTransparent,
        into: &pixels,
        dstOffset: y * rgbaStride
      )
      swap(&prevRow, &curRow)
    }
    return RGBA8Framebuffer(width: w, height: h, bytes: pixels)
  }

  private static func unfilterScanline(
    filter: UInt8,
    source: [UInt8],
    sourceOffset: Int,
    prevRow: [UInt8],
    bpp: Int,
    into curRow: inout [UInt8]
  ) throws(PNGError) {
    let stride = curRow.count
    switch filter {
    case 0:
      for i in 0..<stride {
        curRow[i] = source[sourceOffset + i]
      }
    case 1:
      for i in 0..<stride {
        let left: UInt8 = i >= bpp ? curRow[i - bpp] : 0
        curRow[i] = source[sourceOffset + i] &+ left
      }
    case 2:
      for i in 0..<stride {
        curRow[i] = source[sourceOffset + i] &+ prevRow[i]
      }
    case 3:
      for i in 0..<stride {
        let left: UInt8 = i >= bpp ? curRow[i - bpp] : 0
        let up = prevRow[i]
        let avg = UInt8((Int(left) + Int(up)) >> 1)
        curRow[i] = source[sourceOffset + i] &+ avg
      }
    case 4:
      for i in 0..<stride {
        let left: UInt8 = i >= bpp ? curRow[i - bpp] : 0
        let up = prevRow[i]
        let upLeft: UInt8 = i >= bpp ? prevRow[i - bpp] : 0
        curRow[i] = source[sourceOffset + i] &+ paethPredictor(left, up, upLeft)
      }
    default:
      throw PNGError.invalidFilterType(filter)
    }
  }

  private static func paethPredictor(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> UInt8 {
    let ia = Int(a)
    let ib = Int(b)
    let ic = Int(c)
    let p = ia + ib - ic
    let pa = abs(p - ia)
    let pb = abs(p - ib)
    let pc = abs(p - ic)
    if pa <= pb && pa <= pc { return a }
    if pb <= pc { return b }
    return c
  }

  private static func buildPaletteRGBA(palette: [UInt8]?, transparency: [UInt8]?) -> [UInt8] {
    guard let palette else { return [] }
    let count = palette.count / 3
    var rgba = [UInt8](repeating: 255, count: count * 4)
    for i in 0..<count {
      rgba[i * 4] = palette[i * 3]
      rgba[i * 4 + 1] = palette[i * 3 + 1]
      rgba[i * 4 + 2] = palette[i * 3 + 2]
      if let transparency, i < transparency.count {
        rgba[i * 4 + 3] = transparency[i]
      }
    }
    return rgba
  }

  private static func parseGrayTRNS(_ trns: [UInt8]?, colorType: UInt8) -> UInt16? {
    guard colorType == 0, let trns, trns.count == 2 else { return nil }
    return (UInt16(trns[0]) << 8) | UInt16(trns[1])
  }

  private static func parseRGBTRNS(
    _ trns: [UInt8]?,
    colorType: UInt8
  ) -> (UInt16, UInt16, UInt16)? {
    guard colorType == 2, let trns, trns.count == 6 else { return nil }
    let r = (UInt16(trns[0]) << 8) | UInt16(trns[1])
    let g = (UInt16(trns[2]) << 8) | UInt16(trns[3])
    let b = (UInt16(trns[4]) << 8) | UInt16(trns[5])
    return (r, g, b)
  }

  private static func expandRowToRGBA8(
    curRow: [UInt8],
    width: Int,
    colorType: UInt8,
    paletteRGBA: [UInt8],
    grayTransparent: UInt16?,
    rgbTransparent: (UInt16, UInt16, UInt16)?,
    into pixels: inout [UInt8],
    dstOffset: Int
  ) throws(PNGError) {
    switch colorType {
    case 0:
      for x in 0..<width {
        let g = curRow[x]
        let dst = dstOffset + x * 4
        pixels[dst] = g
        pixels[dst + 1] = g
        pixels[dst + 2] = g
        pixels[dst + 3] = (grayTransparent == UInt16(g)) ? 0 : 255
      }
    case 2:
      for x in 0..<width {
        let r = curRow[x * 3]
        let g = curRow[x * 3 + 1]
        let b = curRow[x * 3 + 2]
        let dst = dstOffset + x * 4
        pixels[dst] = r
        pixels[dst + 1] = g
        pixels[dst + 2] = b
        let isTrans: Bool
        if let key = rgbTransparent {
          isTrans = key.0 == UInt16(r) && key.1 == UInt16(g) && key.2 == UInt16(b)
        } else {
          isTrans = false
        }
        pixels[dst + 3] = isTrans ? 0 : 255
      }
    case 3:
      let paletteCount = paletteRGBA.count / 4
      for x in 0..<width {
        let rawIndex = curRow[x]
        let idx = Int(rawIndex)
        guard idx < paletteCount else { throw PNGError.invalidPaletteIndex(rawIndex) }
        let src = idx * 4
        let dst = dstOffset + x * 4
        pixels[dst] = paletteRGBA[src]
        pixels[dst + 1] = paletteRGBA[src + 1]
        pixels[dst + 2] = paletteRGBA[src + 2]
        pixels[dst + 3] = paletteRGBA[src + 3]
      }
    case 4:
      for x in 0..<width {
        let g = curRow[x * 2]
        let a = curRow[x * 2 + 1]
        let dst = dstOffset + x * 4
        pixels[dst] = g
        pixels[dst + 1] = g
        pixels[dst + 2] = g
        pixels[dst + 3] = a
      }
    case 6:
      for i in 0..<(width * 4) {
        pixels[dstOffset + i] = curRow[i]
      }
    default:
      throw PNGError.unsupportedFormat
    }
  }
}
