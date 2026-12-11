import Testing

@testable import SerenaRender

@Suite("DEFLATE Dynamic Huffman (BTYPE=2)")
struct DeflateDynamicHuffmanTests {
  private struct BitBuilder {
    private var bytes: [UInt8] = []
    private var buffer: UInt64 = 0
    private var bitCount = 0

    mutating func writeBits(_ value: UInt32, count: Int) {
      buffer |= UInt64(value) << UInt64(bitCount)
      bitCount += count
      while bitCount >= 8 {
        bytes.append(UInt8(buffer & 0xFF))
        buffer >>= 8
        bitCount -= 8
      }
    }

    mutating func finish() -> [UInt8] {
      if bitCount > 0 {
        bytes.append(UInt8(buffer & 0xFF))
        buffer = 0
        bitCount = 0
      }
      return bytes
    }
  }

  private func wrapZlib(_ deflatePayload: [UInt8], uncompressed: [UInt8]) -> [UInt8] {
    var out: [UInt8] = [0x78, 0x9C]
    out.append(contentsOf: deflatePayload)
    PNGCodec.appendUInt32BE(PNGCodec.adler32(uncompressed), to: &out)
    return out
  }

  @Test("DeflateCodec inflates real-world zlib BTYPE=2 dynamic Huffman + LZ77 payload bit-exact")
  func inflateRealWorldDynamicHuffman() throws {
    var expected: [UInt8] = []
    let tag = Array("SERENA_DEFLATE_2026_".utf8)
    for i in 0..<600 {
      expected.append(UInt8(0x41 + ((i * 7 + (i / 13)) % 10)))
      if i.isMultiple(of: 5) {
        expected.append(contentsOf: tag)
      }
    }
    // Real zlib level=9 output for `expected` (verified bfinal=1, btype=2).
    let compressed: [UInt8] = [
      0x78, 0xDA, 0xED, 0x90, 0x39, 0x0E, 0x80, 0x30, 0x0C, 0x04, 0xBF, 0x84,
      0x52, 0xD0, 0x1B, 0xEC, 0x1C, 0x08, 0x51, 0x00, 0x7D, 0xFE, 0xFF, 0x0B,
      0xB2, 0xFD, 0xA6, 0xA4, 0xDB, 0x7A, 0xB4, 0x1E, 0x6B, 0xEC, 0x89, 0x3B,
      0x2E, 0xEB, 0x1E, 0xF9, 0xB4, 0x37, 0x7A, 0x5A, 0xD2, 0xDA, 0x6B, 0x6C,
      0x2D, 0x33, 0xB0, 0x1F, 0xC5, 0x8D, 0x2F, 0x06, 0x62, 0xC0, 0x6D, 0x1C,
      0x63, 0xA0, 0xE5, 0xC9, 0x02, 0xEE, 0x9D, 0x01, 0xB8, 0xEB, 0x64, 0x51,
      0x9C, 0x01, 0xB8, 0x1B, 0x03, 0x70, 0xF3, 0x05, 0xDE, 0x62, 0x00, 0xEE,
      0x60, 0x00, 0xDF, 0x9A, 0x22, 0x2A, 0xA2, 0x22, 0x2A, 0xA2, 0x22, 0x2A,
      0xA2, 0x22, 0x2A, 0xA2, 0x22, 0x2A, 0xE2, 0xBF, 0x11, 0x3F, 0x45, 0xA3,
      0x43, 0x2B,
    ]
    #expect(((compressed[2] >> 1) & 3) == 2)
    let (decoded, checksum) = try DeflateCodec.inflateZlib(
      compressed,
      maxOutputSize: expected.count
    )
    #expect(decoded == expected)
    #expect(checksum == PNGCodec.adler32(expected))
  }

  @Test("DeflateCodec handles single-symbol dynamic EOB block and empty distance table")
  func inflateDynamicSingleSymbolAndEmptyDist() throws {
    // HLIT=257, HDIST=1, HCLEN=18; code length 2 for {0, 1, 17, 18}.
    var w = BitBuilder()
    w.writeBits(1, count: 1)  // BFINAL=1
    w.writeBits(2, count: 2)  // BTYPE=2 (dynamic)
    w.writeBits(0, count: 5)  // HLIT=257
    w.writeBits(0, count: 5)  // HDIST=1
    w.writeBits(14, count: 4)  // HCLEN=18
    let clOrderLens: [UInt32] = [0, 2, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
    for l in clOrderLens { w.writeBits(l, count: 3) }
    // 138 + 118 = 256 zeros via cl symbol 18 (canonical 2-bit code 11).
    w.writeBits(0b11, count: 2)
    w.writeBits(127, count: 7)
    w.writeBits(0b11, count: 2)
    w.writeBits(107, count: 7)
    // Sym 256 -> length 1 (cl sym 1, MSB code 01 -> LSB 10).
    w.writeBits(0b10, count: 2)
    // Dist sym 0 -> length 0 (cl sym 0, code 00).
    w.writeBits(0b00, count: 2)
    // Emit EOB symbol 256 (single-symbol code 0).
    w.writeBits(0, count: 1)

    let z = wrapZlib(w.finish(), uncompressed: [])
    let (decoded, _) = try DeflateCodec.inflateZlib(z, maxOutputSize: 16)
    #expect(decoded.isEmpty)
  }

  @Test("DeflateCodec decodes dynamic RLE 16/17/18 crossing the HLIT -> HDIST boundary")
  func inflateDynamicRLECrossesHLITToHDISTBoundary() throws {
    // HLIT = 258 (0...257), HDIST = 4 (0...3) -> total = 262 lengths.
    // LitLen: 0...64 = 0 (65), 65 ('A') = 1, 66...255 = 0 (190), 256 (EOB) = 2, 257 (len 3) = 2.
    // Dist: 0...3 = 2 (filled by a single RLE 16 repeat of length 2 starting at litLen[257]).
    // CL symbols {1, 2, 16, 17, 18} with lengths {2, 2, 2, 3, 3}:
    // canonical MSB codes: 1->00, 2->01, 16->10, 17->110, 18->111.
    var w = BitBuilder()
    w.writeBits(1, count: 1)  // BFINAL=1
    w.writeBits(2, count: 2)  // BTYPE=2
    w.writeBits(1, count: 5)  // HLIT=258
    w.writeBits(3, count: 5)  // HDIST=4
    w.writeBits(14, count: 4)  // HCLEN=18
    let clOrderLens: [UInt32] = [2, 3, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 2]
    for l in clOrderLens { w.writeBits(l, count: 3) }

    // 0...64: 65 zeros via RLE 18 (code 111 -> LSB 0b111, extra = 54).
    w.writeBits(0b111, count: 3)
    w.writeBits(54, count: 7)
    // 65 ('A'): len 1 via cl sym 1 (code 00 -> LSB 0b00).
    w.writeBits(0b00, count: 2)
    // 66...255: 190 zeros = 138 (RLE 18) + 47 (RLE 18) + 5 (RLE 17, code 110 -> LSB 0b011).
    w.writeBits(0b111, count: 3)
    w.writeBits(127, count: 7)
    w.writeBits(0b111, count: 3)
    w.writeBits(36, count: 7)
    w.writeBits(0b011, count: 3)
    w.writeBits(2, count: 3)
    // 256 (EOB): len 2 via cl sym 2 (code 01 -> LSB 0b10).
    w.writeBits(0b10, count: 2)
    // 257 (len 3) + dist 0...3 (5 entries): RLE 16 (code 10 -> LSB 0b01, extra = 2 -> 5 repeats).
    w.writeBits(0b01, count: 2)
    w.writeBits(2, count: 2)

    // Payload: 'A' (0), len 3 (11), dist 1 (00), EOB (10 -> LSB 0b01) -> "AAAA".
    w.writeBits(0, count: 1)
    w.writeBits(0b11, count: 2)
    w.writeBits(0b00, count: 2)
    w.writeBits(0b01, count: 2)

    let expected: [UInt8] = [65, 65, 65, 65]
    let z = wrapZlib(w.finish(), uncompressed: expected)
    let (decoded, checksum) = try DeflateCodec.inflateZlib(z, maxOutputSize: 16)
    #expect(decoded == expected)
    #expect(checksum == PNGCodec.adler32(expected))
  }

  @Test("DeflateCodec rejects invalid HLIT and oversubscribed or incomplete CL trees")
  func rejectMalformedDynamicHeadersAndCLTrees() {
    // 1. HLIT = 287 (bits = 30 > 29).
    var badHLIT = BitBuilder()
    badHLIT.writeBits(1, count: 1)
    badHLIT.writeBits(2, count: 2)
    badHLIT.writeBits(30, count: 5)
    badHLIT.writeBits(0, count: 5)
    badHLIT.writeBits(0, count: 4)
    #expect(throws: PNGError.invalidDeflateStream) {
      _ = try DeflateCodec.inflateZlib(
        wrapZlib(badHLIT.finish(), uncompressed: []),
        maxOutputSize: 64
      )
    }

    // 2. Oversubscribed code-length tree (three symbols of length 1).
    var oversubCL = BitBuilder()
    oversubCL.writeBits(1, count: 1)
    oversubCL.writeBits(2, count: 2)
    oversubCL.writeBits(0, count: 5)
    oversubCL.writeBits(0, count: 5)
    oversubCL.writeBits(0, count: 4)
    oversubCL.writeBits(1, count: 3)
    oversubCL.writeBits(1, count: 3)
    oversubCL.writeBits(1, count: 3)
    oversubCL.writeBits(0, count: 3)
    #expect(throws: PNGError.invalidDeflateStream) {
      _ = try DeflateCodec.inflateZlib(
        wrapZlib(oversubCL.finish(), uncompressed: []),
        maxOutputSize: 64
      )
    }

    // 3. Incomplete code-length tree (only 1 symbol of length 1).
    var incompleteCL = BitBuilder()
    incompleteCL.writeBits(1, count: 1)
    incompleteCL.writeBits(2, count: 2)
    incompleteCL.writeBits(0, count: 5)
    incompleteCL.writeBits(0, count: 5)
    incompleteCL.writeBits(0, count: 4)
    incompleteCL.writeBits(0, count: 3)
    incompleteCL.writeBits(0, count: 3)
    incompleteCL.writeBits(0, count: 3)
    incompleteCL.writeBits(1, count: 3)
    #expect(throws: PNGError.invalidDeflateStream) {
      _ = try DeflateCodec.inflateZlib(
        wrapZlib(incompleteCL.finish(), uncompressed: []),
        maxOutputSize: 64
      )
    }
  }

  @Test("DeflateCodec rejects dynamic RLE 16 at zero, missing EOB, and RLE overflows")
  func rejectMalformedDynamicRLEAndMissingEOB() {
    // 1. RLE symbol 16 at index 0 (no previous code length).
    var rle16AtZero = BitBuilder()
    rle16AtZero.writeBits(1, count: 1)
    rle16AtZero.writeBits(2, count: 2)
    rle16AtZero.writeBits(0, count: 5)
    rle16AtZero.writeBits(0, count: 5)
    rle16AtZero.writeBits(0, count: 4)
    rle16AtZero.writeBits(1, count: 3)
    rle16AtZero.writeBits(1, count: 3)
    rle16AtZero.writeBits(0, count: 3)
    rle16AtZero.writeBits(0, count: 3)
    rle16AtZero.writeBits(0, count: 1)
    rle16AtZero.writeBits(0, count: 2)
    #expect(throws: PNGError.invalidDeflateStream) {
      _ = try DeflateCodec.inflateZlib(
        wrapZlib(rle16AtZero.finish(), uncompressed: []),
        maxOutputSize: 64
      )
    }

    // 2. Missing EOB symbol (litLen[256] == 0).
    var missingEOB = BitBuilder()
    missingEOB.writeBits(1, count: 1)
    missingEOB.writeBits(2, count: 2)
    missingEOB.writeBits(0, count: 5)
    missingEOB.writeBits(0, count: 5)
    missingEOB.writeBits(0, count: 4)
    missingEOB.writeBits(0, count: 3)
    missingEOB.writeBits(0, count: 3)
    missingEOB.writeBits(1, count: 3)
    missingEOB.writeBits(1, count: 3)
    missingEOB.writeBits(1, count: 1)
    missingEOB.writeBits(127, count: 7)
    missingEOB.writeBits(1, count: 1)
    missingEOB.writeBits(109, count: 7)
    #expect(throws: PNGError.invalidDeflateStream) {
      _ = try DeflateCodec.inflateZlib(
        wrapZlib(missingEOB.finish(), uncompressed: []),
        maxOutputSize: 64
      )
    }

    // 3. RLE overflow past hlit + hdist (138 + 138 = 276 > 258).
    var rleOverflow = BitBuilder()
    rleOverflow.writeBits(1, count: 1)
    rleOverflow.writeBits(2, count: 2)
    rleOverflow.writeBits(0, count: 5)
    rleOverflow.writeBits(0, count: 5)
    rleOverflow.writeBits(0, count: 4)
    rleOverflow.writeBits(0, count: 3)
    rleOverflow.writeBits(0, count: 3)
    rleOverflow.writeBits(1, count: 3)
    rleOverflow.writeBits(1, count: 3)
    rleOverflow.writeBits(1, count: 1)
    rleOverflow.writeBits(127, count: 7)
    rleOverflow.writeBits(1, count: 1)
    rleOverflow.writeBits(127, count: 7)
    #expect(throws: PNGError.invalidDeflateStream) {
      _ = try DeflateCodec.inflateZlib(
        wrapZlib(rleOverflow.finish(), uncompressed: []),
        maxOutputSize: 64
      )
    }
  }
}
