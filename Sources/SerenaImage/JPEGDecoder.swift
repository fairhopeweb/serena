package import SerenaRender

/// Pure-Swift ISO/IEC 10918-1 baseline sequential (`SOF0`) and progressive (`SOF2`) DCT JPEG
/// decoder.
package enum JPEGDecoder {
  internal struct ComponentSpec: Sendable {
    let id: UInt8
    let hSample: Int
    let vSample: Int
    let quantTableID: Int
  }

  internal struct FrameHeader: Sendable {
    let width: Int
    let height: Int
    let components: [ComponentSpec]
    let maxH: Int
    let maxV: Int
    let isProgressive: Bool
    let sizing: ImageSizing?
  }

  internal struct ScanComponent: Sendable {
    let frameIndex: Int
    let dcTableID: Int
    let acTableID: Int
  }

  /// Decodes a baseline (`SOF0`) or progressive (`SOF2`) DCT JPEG byte stream into an opaque
  /// `RGBA8Framebuffer`.
  package static func decode(_ bytes: [UInt8]) throws(ImageError) -> RGBA8Framebuffer {
    try decode(bytes, sizing: nil).framebuffer
  }

  static func decode(
    _ bytes: [UInt8], sizing: ImageSizing?
  ) throws(ImageError) -> DecodedBoundedImage {
    guard bytes.count >= 4 else { throw .invalidHeader("JPEG input too short") }
    guard bytes[0] == 0xFF && bytes[1] == 0xD8 else {
      throw .invalidHeader("Missing JPEG SOI marker")
    }

    var quantTables = [[Int]?](repeating: nil, count: 4)
    var dcTables = [HuffmanTable?](repeating: nil, count: 4)
    var acTables = [HuffmanTable?](repeating: nil, count: 4)
    var frame: FrameHeader?
    var progressiveState: ProgressiveState?
    var orientation: EXIFOrientation?
    var restartInterval = 0
    var offset = 2

    while offset < bytes.count {
      let marker = try readNextMarker(bytes, offset: &offset)
      switch marker {
      case 0xD9:
        if let activeFrame = frame, let state = progressiveState, state.scanCount > 0 {
          let scaled = try reconstructProgressive(
            frame: activeFrame,
            state: state,
            quantTables: quantTables
          )
          return activeFrame.image(scaled, orientation: orientation)
        }
        throw .corruptData("JPEG reached EOI before SOS scan")
      case 0x01, 0xD0...0xD7:
        continue
      case 0xE1:
        let payload = try readSegmentPayload(bytes, offset: &offset)
        orientation = orientation ?? .metadata(bytes[payload], jpeg: true)
      case 0xDB:
        let payload = try readSegmentPayload(bytes, offset: &offset)
        try parseDQT(bytes, range: payload, into: &quantTables)
      case 0xC0, 0xC2:
        guard frame == nil else {
          throw .invalidHeader("Duplicate JPEG SOF marker")
        }
        let payload = try readSegmentPayload(bytes, offset: &offset)
        frame = try parseSOF(bytes, range: payload, isProgressive: marker == 0xC2, sizing: sizing)
      case 0xC1, 0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF:
        throw .unsupportedFeature("Unsupported JPEG frame marker 0x\(String(marker, radix: 16))")
      case 0xCC:
        throw .unsupportedFeature("Arithmetic-coded JPEG is not supported")
      case 0xC4:
        let payload = try readSegmentPayload(bytes, offset: &offset)
        try parseDHT(bytes, range: payload, dcTables: &dcTables, acTables: &acTables)
      case 0xDD:
        let payload = try readSegmentPayload(bytes, offset: &offset)
        guard payload.count == 2 else {
          throw .invalidHeader("Invalid JPEG DRI segment length")
        }
        restartInterval = Int(readUInt16BE(bytes, at: payload.lowerBound))
      case 0xDA:
        guard let activeFrame = frame else {
          throw .invalidHeader("JPEG SOS appeared before SOF")
        }
        let payload = try readSegmentPayload(bytes, offset: &offset)
        if let decoded = try handleSOSSegment(
          bytes: bytes, payload: payload, offset: &offset, frame: activeFrame,
          quantTables: quantTables, dcTables: dcTables, acTables: acTables,
          restartInterval: restartInterval,
          progressiveState: &progressiveState, orientation: &orientation
        ) {
          return activeFrame.image(decoded, orientation: orientation)
        }
      default:
        _ = try readSegmentPayload(bytes, offset: &offset)
      }
    }
    throw .corruptData("Missing JPEG SOS or EOI marker")
  }

  private static func handleSOSSegment(
    bytes: [UInt8],
    payload: Range<Int>,
    offset: inout Int,
    frame: FrameHeader,
    quantTables: [[Int]?],
    dcTables: [HuffmanTable?],
    acTables: [HuffmanTable?],
    restartInterval: Int,
    progressiveState: inout ProgressiveState?,
    orientation: inout EXIFOrientation?
  ) throws(ImageError) -> RGBA8Framebuffer? {
    if frame.isProgressive {
      if progressiveState == nil {
        progressiveState = try ProgressiveState(frame: frame)
      }
      let scan = try parseProgressiveSOS(
        bytes, range: payload, frame: frame, dcTables: dcTables, acTables: acTables
      )
      if var state = progressiveState.take() {
        offset = try decodeProgressiveScan(
          bytes: bytes, scanOffset: offset, frame: frame, scan: scan,
          dcTables: dcTables, acTables: acTables, restartInterval: restartInterval, state: &state
        )
        progressiveState = state
      }
      return nil
    }
    let scanComponents = try parseSOS(
      bytes, range: payload, frame: frame,
      quantTables: quantTables, dcTables: dcTables, acTables: acTables
    )
    return try decodeBaselineScan(
      bytes: bytes, scanOffset: offset, frame: frame, scanComponents: scanComponents,
      quantTables: quantTables, dcTables: dcTables, acTables: acTables,
      restartInterval: restartInterval, orientation: &orientation
    )
  }

  /// The supported baseline scan contains all components. Metadata may precede EOI.
  internal static func validateBaselineEnd(
    _ bytes: [UInt8], at start: Int, orientation: inout EXIFOrientation?
  ) throws(ImageError) {
    var offset = start
    while offset < bytes.count {
      switch try readNextMarker(bytes, offset: &offset) {
      case 0xD9: return
      case 0xE1:
        let payload = try readSegmentPayload(bytes, offset: &offset)
        orientation = orientation ?? .metadata(bytes[payload], jpeg: true)
      case 0xE0...0xEF, 0xFE: _ = try readSegmentPayload(bytes, offset: &offset)
      default: throw .corruptData("Unexpected marker after baseline JPEG scan")
      }
    }
    throw .corruptData("Missing JPEG EOI marker")
  }

  private static func readNextMarker(
    _ bytes: [UInt8],
    offset: inout Int
  ) throws(ImageError) -> UInt8 {
    guard offset < bytes.count && bytes[offset] == 0xFF else {
      throw .invalidHeader("Expected JPEG 0xFF marker prefix")
    }
    while offset < bytes.count && bytes[offset] == 0xFF {
      offset += 1
    }
    guard offset < bytes.count else {
      throw .corruptData("Truncated JPEG marker")
    }
    let marker = bytes[offset]
    offset += 1
    guard marker != 0x00 else {
      throw .invalidHeader("Unexpected stuffed 0xFF 0x00 outside entropy scan")
    }
    return marker
  }

  private static func readSegmentPayload(
    _ bytes: [UInt8],
    offset: inout Int
  ) throws(ImageError) -> Range<Int> {
    guard offset + 2 <= bytes.count else {
      throw .corruptData("Truncated JPEG segment length")
    }
    let length = Int(readUInt16BE(bytes, at: offset))
    guard length >= 2 else {
      throw .invalidHeader("JPEG segment length < 2")
    }
    let start = offset + 2
    let end = offset + length
    guard end <= bytes.count else {
      throw .corruptData("Truncated JPEG segment payload")
    }
    offset = end
    return start..<end
  }
}

extension JPEGDecoder.FrameHeader {
  fileprivate func image(
    _ scaled: RGBA8Framebuffer, orientation: EXIFOrientation?
  ) -> DecodedBoundedImage {
    DecodedBoundedImage(
      scaled: scaled, width: width, height: height, orientation: orientation ?? .upright
    )
  }
}

extension JPEGDecoder {
  private static func parseSOF(
    _ bytes: [UInt8],
    range: Range<Int>,
    isProgressive: Bool,
    sizing: ImageSizing?
  ) throws(ImageError) -> FrameHeader {
    guard range.count >= 6 else {
      throw .invalidHeader("Truncated JPEG SOF header")
    }
    let base = range.lowerBound
    let precision = bytes[base]
    guard precision == 8 else {
      throw .unsupportedFeature("Unsupported JPEG sample precision \(precision)")
    }
    let height = Int(readUInt16BE(bytes, at: base + 1))
    let width = Int(readUInt16BE(bytes, at: base + 3))
    try ImageDecoder.validateDimensions(width: width, height: height)

    let count = Int(bytes[base + 5])
    guard count == 1 || count == 3 else {
      throw .unsupportedFeature("Unsupported JPEG component count \(count)")
    }
    guard range.count == 6 + count * 3 else {
      throw .invalidHeader("Malformed JPEG SOF0 component table")
    }

    var components: [ComponentSpec] = []
    components.reserveCapacity(count)
    var seenIDs: Set<UInt8> = []
    var maxH = 1
    var maxV = 1
    var blocksPerMCU = 0

    for i in 0..<count {
      let off = base + 6 + i * 3
      let id = bytes[off]
      guard seenIDs.insert(id).inserted else {
        throw .invalidHeader("Duplicate JPEG component ID \(id)")
      }
      let sampling = bytes[off + 1]
      let h = Int(sampling >> 4)
      let v = Int(sampling & 0x0F)
      let tq = Int(bytes[off + 2])
      guard h >= 1 && h <= 4 && v >= 1 && v <= 4 && tq < 4 else {
        throw .invalidHeader("Invalid JPEG component sampling or quantization selector")
      }
      maxH = max(maxH, h)
      maxV = max(maxV, v)
      blocksPerMCU += h * v
      components.append(ComponentSpec(id: id, hSample: h, vSample: v, quantTableID: tq))
    }
    guard blocksPerMCU <= 10 else {
      throw .invalidHeader("JPEG MCU exceeds ITU-T T.81 limit of 10 blocks")
    }
    for comp in components {
      guard maxH % comp.hSample == 0 && maxV % comp.vSample == 0 else {
        throw .unsupportedFeature("Unsupported non-divisible JPEG subsampling factors")
      }
    }
    return FrameHeader(
      width: width,
      height: height,
      components: components,
      maxH: maxH,
      maxV: maxV,
      isProgressive: isProgressive,
      sizing: sizing
    )
  }

  private static func parseSOS(
    _ bytes: [UInt8],
    range: Range<Int>,
    frame: FrameHeader,
    quantTables: [[Int]?],
    dcTables: [HuffmanTable?],
    acTables: [HuffmanTable?]
  ) throws(ImageError) -> [ScanComponent] {
    guard range.count >= 4 else {
      throw .invalidHeader("Truncated JPEG SOS header")
    }
    let base = range.lowerBound
    let numScanComponents = Int(bytes[base])
    guard numScanComponents == frame.components.count else {
      throw .unsupportedFeature("Non-interleaved multi-scan JPEG is not supported")
    }
    guard range.count == 4 + numScanComponents * 2 else {
      throw .invalidHeader("Malformed JPEG SOS header length")
    }

    var scanComponents: [ScanComponent] = []
    scanComponents.reserveCapacity(numScanComponents)
    var seenFrameIndices: Set<Int> = []
    for i in 0..<numScanComponents {
      let cs = bytes[base + 1 + i * 2]
      let tdTa = bytes[base + 2 + i * 2]
      let td = Int(tdTa >> 4)
      let ta = Int(tdTa & 0x0F)
      guard let frameIndex = frame.components.firstIndex(where: { $0.id == cs }),
        seenFrameIndices.insert(frameIndex).inserted
      else {
        throw .invalidHeader("Invalid or duplicate component selector in JPEG SOS")
      }
      let qID = frame.components[frameIndex].quantTableID
      guard td < 4 && ta < 4,
        dcTables[td] != nil,
        acTables[ta] != nil,
        quantTables[qID] != nil
      else {
        throw .invalidHeader("Missing JPEG Huffman or quantization table for scan component")
      }
      scanComponents.append(ScanComponent(frameIndex: frameIndex, dcTableID: td, acTableID: ta))
    }

    let ss = bytes[base + 1 + numScanComponents * 2]
    let se = bytes[base + 2 + numScanComponents * 2]
    let ahAl = bytes[base + 3 + numScanComponents * 2]
    guard ss == 0 && se == 63 && ahAl == 0 else {
      throw .unsupportedFeature("Unsupported spectral selection or successive approximation")
    }
    return scanComponents
  }

  internal static func readUInt16BE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
    (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
  }
}
