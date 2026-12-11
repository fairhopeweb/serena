import SerenaImage
import SerenaRender

/// Synthetic binary builders for Phase 40 WebP, GIF89a, APNG, and ICC v2/v4 tests.
internal enum Phase40TestBuilders {
  static func makeVP8XWebP(
    width: Int,
    height: Int,
    flags: UInt8,
    extraChunks: [(String, [UInt8])],
    vp8: [UInt8]
  ) -> [UInt8] {
    var body: [UInt8] = Array("WEBP".utf8)
    let wMinus1 = UInt32(width - 1)
    let hMinus1 = UInt32(height - 1)
    let vp8x: [UInt8] = [
      flags, 0, 0, 0,
      UInt8(wMinus1 & 0xFF), UInt8((wMinus1 >> 8) & 0xFF), UInt8((wMinus1 >> 16) & 0xFF),
      UInt8(hMinus1 & 0xFF), UInt8((hMinus1 >> 8) & 0xFF), UInt8((hMinus1 >> 16) & 0xFF),
    ]
    appendRIFFChunk("VP8X", vp8x, to: &body)
    for (tag, data) in extraChunks {
      appendRIFFChunk(tag, data, to: &body)
    }
    appendRIFFChunk("VP8 ", vp8, to: &body)
    var out: [UInt8] = Array("RIFF".utf8)
    TestWebPEncoder.appendUInt32LE(UInt32(body.count), to: &out)
    out.append(contentsOf: body)
    return out
  }

  static func appendRIFFChunk(_ tag: String, _ payload: [UInt8], to out: inout [UInt8]) {
    out.append(contentsOf: tag.utf8)
    TestWebPEncoder.appendUInt32LE(UInt32(payload.count), to: &out)
    out.append(contentsOf: payload)
    if (payload.count & 1) != 0 { out.append(0) }
  }

  static func makeMultiFrameGIF89a() -> [UInt8] {
    var out: [UInt8] = Array("GIF89a".utf8)
    // Logical screen 4x4, GCT flag=1, size=1 (4 colors: red, green, blue, transparent/black).
    out.append(contentsOf: [4, 0, 4, 0, 0x91, 0, 0])
    out.append(contentsOf: [255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0])
    // NETSCAPE2.0 loopCount = 3.
    out.append(contentsOf: [0x21, 0xFF, 11])
    out.append(contentsOf: "NETSCAPE2.0".utf8)
    out.append(contentsOf: [3, 1, 3, 0, 0])
    appendGIFFrame(
      to: &out, left: 0, top: 0, width: 4, height: 4, interlaced: true,
      disposal: 1, delayCs: 5, transparentIndex: nil, indices: [UInt8](repeating: 0, count: 16)
    )
    appendGIFFrame(
      to: &out, left: 0, top: 0, width: 2, height: 1, interlaced: false,
      disposal: 3, delayCs: 6, transparentIndex: 3, indices: [3, 1]
    )
    appendGIFFrame(
      to: &out, left: 2, top: 0, width: 1, height: 1, interlaced: false,
      disposal: 2, delayCs: 7, transparentIndex: nil, indices: [2]
    )
    out.append(0x3B)
    return out
  }

  private static func appendGIFFrame(
    to out: inout [UInt8],
    left: Int,
    top: Int,
    width: Int,
    height: Int,
    interlaced: Bool,
    disposal: UInt8,
    delayCs: UInt16,
    transparentIndex: UInt8?,
    indices: [UInt8]
  ) {
    let packedGCE = (disposal << 2) | (transparentIndex != nil ? 1 : 0)
    out.append(contentsOf: [
      0x21, 0xF9, 4, packedGCE,
      UInt8(delayCs & 0xFF), UInt8(delayCs >> 8), transparentIndex ?? 0, 0,
    ])
    out.append(contentsOf: [
      0x2C,
      UInt8(left & 0xFF), UInt8(left >> 8), UInt8(top & 0xFF), UInt8(top >> 8),
      UInt8(width & 0xFF), UInt8(width >> 8), UInt8(height & 0xFF), UInt8(height >> 8),
      interlaced ? 0x40 : 0x00,
    ])
    out.append(2)
    var bits: UInt64 = 0
    var bitCount = 0
    var lzwBytes: [UInt8] = []
    let emit: (Int) -> Void = { code in
      bits |= UInt64(code) << UInt64(bitCount)
      bitCount += 3
      while bitCount >= 8 {
        lzwBytes.append(UInt8(bits & 0xFF))
        bits >>= 8
        bitCount -= 8
      }
    }
    emit(4)
    for (idx, px) in indices.enumerated() {
      emit(Int(px))
      if idx > 0 && idx % 2 == 0 { emit(4) }
    }
    emit(5)
    if bitCount > 0 { lzwBytes.append(UInt8(bits & 0xFF)) }
    out.append(UInt8(lzwBytes.count))
    out.append(contentsOf: lzwBytes)
    out.append(0)
  }

  static func makeMultiFrameAPNG() -> [UInt8] {
    var out = PNGCodec.signature
    out.append(contentsOf: makePNGChunk("IHDR", [0, 0, 0, 2, 0, 0, 0, 2, 8, 6, 0, 0, 0]))
    out.append(contentsOf: makePNGChunk("acTL", [0, 0, 0, 3, 0, 0, 0, 2]))
    out.append(contentsOf: makeFCTL(seq: 0, w: 2, h: 2, x: 0, y: 0, dispose: 0, blend: 0))
    let f0Raw: [UInt8] = [0, 200, 0, 0, 255, 200, 0, 0, 255, 0, 200, 0, 0, 255, 200, 0, 0, 255]
    out.append(contentsOf: makePNGChunk("IDAT", zlibStored(f0Raw)))
    out.append(contentsOf: makeFCTL(seq: 1, w: 1, h: 1, x: 1, y: 1, dispose: 2, blend: 1))
    out.append(contentsOf: makePNGChunk("fdAT", [0, 0, 0, 2] + zlibStored([0, 0, 200, 0, 128])))
    out.append(contentsOf: makeFCTL(seq: 3, w: 1, h: 1, x: 0, y: 0, dispose: 1, blend: 0))
    out.append(contentsOf: makePNGChunk("fdAT", [0, 0, 0, 4] + zlibStored([0, 0, 0, 255, 255])))
    out.append(contentsOf: makePNGChunk("IEND", []))
    return out
  }

  private static func makeFCTL(
    seq: UInt32, w: UInt32, h: UInt32, x: UInt32, y: UInt32, dispose: UInt8, blend: UInt8
  ) -> [UInt8] {
    var d: [UInt8] = []
    appendUInt32BE(seq, to: &d)
    appendUInt32BE(w, to: &d)
    appendUInt32BE(h, to: &d)
    appendUInt32BE(x, to: &d)
    appendUInt32BE(y, to: &d)
    d.append(contentsOf: [0, 5, 0, 100, dispose, blend])
    return makePNGChunk("fcTL", d)
  }

  static func makeDisplayP3ICCProfile() -> [UInt8] {
    let adapt = Matrix3x3.bradfordAdaptation(
      from: ColorSpaceProfile.d65WhiteXYZ, to: ColorSpaceProfile.d50WhiteXYZ
    )
    let p3D50 = adapt.multiplied(by: ColorSpaceProfile.displayP3.toXYZD65)
    let rXYZ = makeXYZTag(p3D50.m00, p3D50.m10, p3D50.m20)
    let gXYZ = makeXYZTag(p3D50.m01, p3D50.m11, p3D50.m21)
    let bXYZ = makeXYZTag(p3D50.m02, p3D50.m12, p3D50.m22)
    var trc: [UInt8] = Array("para".utf8) + [0, 0, 0, 0, 0, 3, 0, 0]
    for v: Float in [2.4, 1.0 / 1.055, 0.055 / 1.055, 1.0 / 12.92, 0.04045] {
      appendS15Fixed16(v, to: &trc)
    }

    let tagDefs: [(String, [UInt8])] = [
      ("rXYZ", rXYZ), ("gXYZ", gXYZ), ("bXYZ", bXYZ),
      ("rTRC", trc), ("gTRC", trc), ("bTRC", trc),
    ]
    var dataOffset = 132 + tagDefs.count * 12
    var table: [UInt8] = []
    var payloads: [UInt8] = []
    for (sig, payload) in tagDefs {
      table.append(contentsOf: sig.utf8)
      appendUInt32BE(UInt32(dataOffset), to: &table)
      appendUInt32BE(UInt32(payload.count), to: &table)
      payloads.append(contentsOf: payload)
      dataOffset += payload.count
    }

    var header = [UInt8](repeating: 0, count: 128)
    let totalSize = UInt32(dataOffset)
    header[0] = UInt8((totalSize >> 24) & 0xFF)
    header[1] = UInt8((totalSize >> 16) & 0xFF)
    header[2] = UInt8((totalSize >> 8) & 0xFF)
    header[3] = UInt8(totalSize & 0xFF)
    for (i, b) in Array("RGB XYZ ".utf8).enumerated() { header[16 + i] = b }
    for (i, b) in Array("acsp".utf8).enumerated() { header[36 + i] = b }
    var d50: [UInt8] = []
    appendS15Fixed16(ColorSpaceProfile.d50WhiteXYZ.x, to: &d50)
    appendS15Fixed16(ColorSpaceProfile.d50WhiteXYZ.y, to: &d50)
    appendS15Fixed16(ColorSpaceProfile.d50WhiteXYZ.z, to: &d50)
    for (i, b) in d50.enumerated() { header[68 + i] = b }

    var out = header
    appendUInt32BE(UInt32(tagDefs.count), to: &out)
    out.append(contentsOf: table)
    out.append(contentsOf: payloads)
    return out
  }

  private static func makeXYZTag(_ x: Float, _ y: Float, _ z: Float) -> [UInt8] {
    var out: [UInt8] = Array("XYZ ".utf8) + [0, 0, 0, 0]
    appendS15Fixed16(x, to: &out)
    appendS15Fixed16(y, to: &out)
    appendS15Fixed16(z, to: &out)
    return out
  }

  static func insertPNGChunkBeforeIDAT(_ png: [UInt8], type: String, data: [UInt8]) -> [UInt8] {
    Array(png[0..<33]) + makePNGChunk(type, data) + Array(png[33...])
  }

  static func insertMultiChunkAPP2ICC(_ jpeg: [UInt8], icc: [UInt8], parts: Int) -> [UInt8] {
    let chunkSize = (icc.count + parts - 1) / parts
    var segments: [UInt8] = []
    for seq in stride(from: parts, through: 1, by: -1) {
      let start = (seq - 1) * chunkSize
      let end = min(icc.count, start + chunkSize)
      let slice = Array(icc[start..<end])
      let body: [UInt8] = Array("ICC_PROFILE\0".utf8) + [UInt8(seq), UInt8(parts)] + slice
      let segLen = UInt16(body.count + 2)
      segments.append(contentsOf: [0xFF, 0xE2, UInt8(segLen >> 8), UInt8(segLen & 0xFF)])
      segments.append(contentsOf: body)
    }
    return Array(jpeg[0..<2]) + segments + Array(jpeg[2...])
  }

  static func makePNGChunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
    let typeBytes = Array(type.utf8)
    var out: [UInt8] = []
    appendUInt32BE(UInt32(data.count), to: &out)
    out.append(contentsOf: typeBytes)
    out.append(contentsOf: data)
    appendUInt32BE(PNGCodec.crc32(typeBytes + data), to: &out)
    return out
  }

  static func zlibStored(_ raw: [UInt8]) -> [UInt8] {
    let len16 = UInt16(raw.count)
    let nlen16 = ~len16
    var out: [UInt8] = [
      0x78, 0x01, 0x01,
      UInt8(len16 & 0xFF), UInt8(len16 >> 8), UInt8(nlen16 & 0xFF), UInt8(nlen16 >> 8),
    ]
    out.append(contentsOf: raw)
    appendUInt32BE(PNGCodec.adler32(raw), to: &out)
    return out
  }

  static func appendUInt32BE(_ value: UInt32, to out: inout [UInt8]) {
    out.append(UInt8((value >> 24) & 0xFF))
    out.append(UInt8((value >> 16) & 0xFF))
    out.append(UInt8((value >> 8) & 0xFF))
    out.append(UInt8(value & 0xFF))
  }

  static func appendS15Fixed16(_ value: Float, to out: inout [UInt8]) {
    let fixed = Int32((Double(value) * 65_536.0).rounded())
    appendUInt32BE(UInt32(bitPattern: fixed), to: &out)
  }

  static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8)
      | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
  }
}
