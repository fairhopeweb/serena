import SerenaCLIKit
import SerenaRender
import Testing

@Suite("Archive DEFLATE block selection")
struct ArchiveDeflateTests {
  @Test(
    "Incompressible gzip uses stored blocks with exact LEN, NLEN and BFINAL",
    arguments: [256, 65_535, 65_536, 131_070])
  func storedFallback(count: Int) throws {
    var state: UInt32 = 1
    let input = (0..<count).map { _ -> UInt8 in
      state = state &* 1_664_525 &+ 1_013_904_223
      return UInt8(state >> 24)
    }
    let gzip = PureArchiveEncoder.encodeGzip(input)
    let blocks = (count + 65_534) / 65_535
    try #require(gzip.count == 10 + count + 5 * blocks + 8)
    for block in 0..<blocks {
      let offset = block * 65_535
      let size = min(count - offset, 65_535)
      let start = 10 + offset + 5 * block
      let low = UInt8(truncatingIfNeeded: size)
      let high = UInt8(size >> 8)
      let final: UInt8 = block == blocks - 1 ? 1 : 0
      #expect(Array(gzip[start..<(start + 5)]) == [final, low, high, ~low, ~high])
      let dataStart = start + 5
      #expect(gzip[dataStart..<(dataStart + size)] == input[offset..<(offset + size)])
    }
    #expect(
      Array(gzip.suffix(8)) == littleEndian(PNGCodec.crc32(input)) + littleEndian(UInt32(count)))
  }

  @Test("Tiny inputs and repeated matches across a 32 KiB window use fixed Huffman")
  func fixedBlocks() throws {
    let pattern = (0..<258).map { UInt8(truncatingIfNeeded: $0) }
    let window = pattern + [UInt8](repeating: 0, count: 32_768 - pattern.count)
    for input: [UInt8] in [[], [0xFF], [0xFE, 0xFF], window + window + pattern] {
      let gzip = PureArchiveEncoder.encodeGzip(input)
      try #require(gzip.count >= 20)
      #expect(gzip[10] & 7 == 3)
      var zlib: [UInt8] = [0x78, 0x9C]
      zlib.append(contentsOf: gzip.dropFirst(10).dropLast(8))
      zlib.append(contentsOf: littleEndian(PNGCodec.adler32(input)).reversed())
      let (decoded, _) = try DeflateCodec.inflateZlib(zlib, maxOutputSize: input.count)
      #expect(decoded == input)
    }
  }

  private func littleEndian(_ value: UInt32) -> [UInt8] {
    [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) }
  }
}
