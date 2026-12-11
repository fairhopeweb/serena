public import SerenaRender

/// Pure-Swift Animated PNG (APNG) decoder supporting `acTL`, `fcTL`, and `fdAT` chunks with
/// full canvas disposal (`NONE`, `BACKGROUND`, `PREVIOUS`) and Porter-Duff blending (`SOURCE`,
/// `OVER`), falling back gracefully to a 1-frame `AnimatedImage` for static PNG streams.
public enum APNGDecoder {
  private static let maxFrames = 1_024
  private static let maxTotalPixels = 67_108_864

  private struct FrameControl {
    let width: Int
    let height: Int
    let xOffset: Int
    let yOffset: Int
    let durationMs: Int
    let disposeOp: UInt8
    let blendOp: UInt8
    var dataChunks: [[UInt8]] = []
  }

  private struct ParsedAPNG {
    let canvasWidth: Int
    let canvasHeight: Int
    let ihdrTail: [UInt8]
    let plte: [UInt8]?
    let trns: [UInt8]?
    let numFrames: Int
    let loopCount: Int
    let frames: [FrameControl]
  }

  /// Decodes the first animation frame (or static PNG image) into an `RGBA8Framebuffer`.
  public static func decode(_ bytes: [UInt8]) throws(ImageError) -> RGBA8Framebuffer {
    let animated = try decodeAnimated(bytes)
    guard let first = animated.frames.first else {
      throw .corruptData("APNG contains no decodable frames")
    }
    return first.image
  }

  /// Decodes an APNG stream into an `AnimatedImage`, or decodes a static PNG into a 1-frame
  /// `AnimatedImage` when no `acTL` chunk is present.
  public static func decodeAnimated(_ bytes: [UInt8]) throws(ImageError) -> AnimatedImage {
    guard bytes.count >= 8 && Array(bytes[0..<8]) == PNGCodec.signature else {
      throw .invalidHeader("Invalid PNG/APNG signature")
    }
    guard let parsed = try parseChunks(bytes) else {
      let fb = try decodeStaticPNG(bytes)
      return AnimatedImage(
        width: fb.width,
        height: fb.height,
        frames: [AnimatedImageFrame(image: fb, durationMs: 0)],
        loopCount: 1
      )
    }
    return try renderFrames(parsed)
  }

  private struct ChunkParseState {
    var canvasW = 0
    var canvasH = 0
    var ihdrTail: [UInt8] = []
    var plte: [UInt8]?
    var trns: [UInt8]?
    var hasACTL = false
    var numFrames = 0
    var loopCount = 0
    var expectedSeq: UInt32 = 0
    var seenAnyChunk = false
    var seenIDAT = false
    var seenIEND = false
    var frames: [FrameControl] = []
    var activeFrameIndex: Int?
    var idatBelongsToFrame0 = false
  }

  private static func parseChunks(_ bytes: [UInt8]) throws(ImageError) -> ParsedAPNG? {
    var pos = 8
    var state = ChunkParseState()

    while pos + 12 <= bytes.count {
      let lenU32 = readUInt32BE(bytes, at: pos)
      guard lenU32 <= UInt32(Int32.max) else { throw .corruptData("APNG chunk length too large") }
      let len = Int(lenU32)
      let typeStart = pos + 4
      let dataStart = pos + 8
      let (dataEnd, ov1) = dataStart.addingReportingOverflow(len)
      let (chunkEnd, ov2) = dataEnd.addingReportingOverflow(4)
      guard !ov1 && !ov2 && chunkEnd <= bytes.count else {
        throw .corruptData("Truncated APNG chunk")
      }
      let storedCRC = readUInt32BE(bytes, at: dataEnd)
      guard storedCRC == PNGCodec.crc32(bytes[typeStart..<dataEnd]) else {
        throw .corruptData("APNG chunk CRC mismatch")
      }
      let type = readUInt32BE(bytes, at: typeStart)
      let payload = Array(bytes[dataStart..<dataEnd])
      pos = chunkEnd
      if try processChunk(type: type, payload: payload, state: &state) { break }
    }

    guard !state.ihdrTail.isEmpty else {
      throw .invalidHeader("Missing PNG/APNG IHDR chunk")
    }
    guard state.seenIEND else {
      throw .corruptData("Missing PNG/APNG IEND chunk")
    }
    guard state.hasACTL else { return nil }
    guard state.frames.count == state.numFrames else {
      throw .corruptData("APNG frame count does not match acTL")
    }
    return ParsedAPNG(
      canvasWidth: state.canvasW,
      canvasHeight: state.canvasH,
      ihdrTail: state.ihdrTail,
      plte: state.plte,
      trns: state.trns,
      numFrames: state.numFrames,
      loopCount: state.loopCount,
      frames: state.frames
    )
  }

  private static func processChunk(
    type: UInt32,
    payload: [UInt8],
    state: inout ChunkParseState
  ) throws(ImageError) -> Bool {
    if type == 0x4948_4452 {  // IHDR
      guard !state.seenAnyChunk && payload.count == 13 && state.ihdrTail.isEmpty else {
        throw .invalidHeader("Invalid or misplaced APNG IHDR chunk")
      }
      state.seenAnyChunk = true
      state.canvasW = Int(readUInt32BE(payload, at: 0))
      state.canvasH = Int(readUInt32BE(payload, at: 4))
      try ImageDecoder.validateDimensions(width: state.canvasW, height: state.canvasH)
      state.ihdrTail = Array(payload[8..<13])
      return false
    }
    guard !state.ihdrTail.isEmpty else {
      throw .invalidHeader("PNG/APNG chunk appeared before IHDR")
    }
    state.seenAnyChunk = true
    switch type {
    case 0x504C_5445:  // PLTE
      state.plte = payload
    case 0x7452_4E53:  // tRNS
      state.trns = payload
    case 0x6163_544C:  // acTL
      try parseACTL(payload, state: &state)
    case 0x6663_544C:  // fcTL
      try handleFCTL(payload, state: &state)
    case 0x4944_4154:  // IDAT
      state.seenIDAT = true
      if state.hasACTL && state.idatBelongsToFrame0, state.activeFrameIndex == 0 {
        state.frames[0].dataChunks.append(payload)
      }
    case 0x6664_4154:  // fdAT
      try handleFDAT(payload, state: &state)
    case 0x4945_4E44:  // IEND
      guard payload.isEmpty else { throw .corruptData("Invalid APNG IEND chunk") }
      state.seenIEND = true
      return true
    default:
      break
    }
    return false
  }

  private static func parseACTL(
    _ payload: [UInt8],
    state: inout ChunkParseState
  ) throws(ImageError) {
    guard !state.ihdrTail.isEmpty && !state.hasACTL && !state.seenIDAT && payload.count == 8 else {
      throw .corruptData("Invalid or misplaced APNG acTL chunk")
    }
    state.hasACTL = true
    let rawFrames = readUInt32BE(payload, at: 0)
    guard rawFrames > 0 && rawFrames <= UInt32(maxFrames) else {
      throw .corruptData("APNG frame count \(rawFrames) out of bounds")
    }
    state.numFrames = Int(rawFrames)
    state.loopCount = Int(min(readUInt32BE(payload, at: 4), UInt32(Int32.max)))
    let (totalPixels, ov) = (state.canvasW * state.canvasH)
      .multipliedReportingOverflow(by: state.numFrames)
    if ov || totalPixels > maxTotalPixels {
      throw .dimensionsTooLarge(width: state.canvasW, height: state.canvasH)
    }
  }

  private static func handleFCTL(
    _ payload: [UInt8],
    state: inout ChunkParseState
  ) throws(ImageError) {
    guard state.hasACTL else { return }
    let fctl = try parseFCTL(
      payload,
      expectedSeq: &state.expectedSeq,
      canvasW: state.canvasW,
      canvasH: state.canvasH
    )
    if !state.seenIDAT && state.frames.isEmpty {
      guard
        fctl.width == state.canvasW && fctl.height == state.canvasH
          && fctl.xOffset == 0 && fctl.yOffset == 0
      else {
        throw .corruptData("APNG default-image fcTL must cover full canvas")
      }
      state.idatBelongsToFrame0 = true
    }
    guard state.frames.count < state.numFrames else {
      throw .corruptData("APNG has more fcTL chunks than acTL num_frames")
    }
    state.frames.append(fctl)
    state.activeFrameIndex = state.frames.count - 1
  }

  private static func handleFDAT(
    _ payload: [UInt8],
    state: inout ChunkParseState
  ) throws(ImageError) {
    guard state.hasACTL else { return }
    guard state.seenIDAT && payload.count >= 4 else {
      throw .corruptData("Invalid or misplaced APNG fdAT chunk")
    }
    guard readUInt32BE(payload, at: 0) == state.expectedSeq else {
      throw .corruptData("APNG fdAT sequence number mismatch")
    }
    state.expectedSeq &+= 1
    guard let idx = state.activeFrameIndex, !(state.idatBelongsToFrame0 && idx == 0) else {
      throw .corruptData("APNG fdAT missing preceding fcTL")
    }
    state.frames[idx].dataChunks.append(Array(payload[4...]))
  }
}

extension APNGDecoder {

  private static func parseFCTL(
    _ payload: [UInt8],
    expectedSeq: inout UInt32,
    canvasW: Int,
    canvasH: Int
  ) throws(ImageError) -> FrameControl {
    guard payload.count == 26 else {
      throw .corruptData("Invalid APNG fcTL length \(payload.count)")
    }
    let seq = readUInt32BE(payload, at: 0)
    guard seq == expectedSeq else {
      throw .corruptData("APNG fcTL sequence number mismatch")
    }
    expectedSeq &+= 1

    let w = readUInt32BE(payload, at: 4)
    let h = readUInt32BE(payload, at: 8)
    let x = readUInt32BE(payload, at: 12)
    let y = readUInt32BE(payload, at: 16)
    let delayNum = readUInt16BE(payload, at: 20)
    let delayDen = readUInt16BE(payload, at: 22)
    let disposeOp = payload[24]
    let blendOp = payload[25]

    guard disposeOp <= 2 && blendOp <= 1 else {
      throw .corruptData("Invalid APNG fcTL dispose/blend op")
    }
    guard w > 0 && h > 0 else {
      throw .corruptData("APNG frame dimensions must be positive")
    }
    let xEnd = UInt64(x) + UInt64(w)
    let yEnd = UInt64(y) + UInt64(h)
    guard xEnd <= UInt64(canvasW) && yEnd <= UInt64(canvasH) else {
      throw .corruptData("APNG frame rectangle exceeds canvas bounds")
    }
    let den = delayDen == 0 ? 100 : Int(delayDen)
    let durationMs = (Int(delayNum) * 1_000 + den / 2) / den
    return FrameControl(
      width: Int(w),
      height: Int(h),
      xOffset: Int(x),
      yOffset: Int(y),
      durationMs: durationMs,
      disposeOp: disposeOp,
      blendOp: blendOp
    )
  }

  private static func renderFrames(_ parsed: ParsedAPNG) throws(ImageError) -> AnimatedImage {
    let canvasW = parsed.canvasWidth
    let canvasH = parsed.canvasHeight
    var canvas = [UInt8](repeating: 0, count: canvasW * canvasH * 4)
    var outFrames: [AnimatedImageFrame] = []
    outFrames.reserveCapacity(parsed.frames.count)

    for (index, frame) in parsed.frames.enumerated() {
      guard !frame.dataChunks.isEmpty else {
        throw .corruptData("APNG frame \(index) has no image data")
      }
      let framePNG = synthesizeFramePNG(frame: frame, parsed: parsed)
      let decoded = try decodeStaticPNG(framePNG)
      guard decoded.width == frame.width && decoded.height == frame.height else {
        throw .corruptData("Decoded APNG frame dimensions mismatch")
      }

      let effectiveDispose: UInt8 = (index == 0 && frame.disposeOp == 2) ? 1 : frame.disposeOp
      let previousCanvas: [UInt8]? = effectiveDispose == 2 ? canvas : nil

      compositeFrame(
        decoded: decoded,
        frame: frame,
        canvasW: canvasW,
        canvas: &canvas
      )
      outFrames.append(
        AnimatedImageFrame(
          image: RGBA8Framebuffer(width: canvasW, height: canvasH, bytes: canvas),
          durationMs: frame.durationMs
        )
      )
      applyDisposal(
        disposeOp: effectiveDispose,
        frame: frame,
        canvasW: canvasW,
        previousCanvas: previousCanvas,
        canvas: &canvas
      )
    }

    return AnimatedImage(
      width: canvasW,
      height: canvasH,
      frames: outFrames,
      loopCount: parsed.loopCount
    )
  }

  private static func synthesizeFramePNG(
    frame: FrameControl,
    parsed: ParsedAPNG
  ) -> [UInt8] {
    var png = PNGCodec.signature
    var ihdr: [UInt8] = []
    ihdr.reserveCapacity(13)
    appendUInt32BE(UInt32(frame.width), to: &ihdr)
    appendUInt32BE(UInt32(frame.height), to: &ihdr)
    ihdr.append(contentsOf: parsed.ihdrTail)
    appendChunk(type: [0x49, 0x48, 0x44, 0x52], data: ihdr, to: &png)
    if let plte = parsed.plte {
      appendChunk(type: [0x50, 0x4C, 0x54, 0x45], data: plte, to: &png)
    }
    if let trns = parsed.trns {
      appendChunk(type: [0x74, 0x52, 0x4E, 0x53], data: trns, to: &png)
    }
    for chunk in frame.dataChunks {
      appendChunk(type: [0x49, 0x44, 0x41, 0x54], data: chunk, to: &png)
    }
    appendChunk(type: [0x49, 0x45, 0x4E, 0x44], data: [], to: &png)
    return png
  }

  private static func compositeFrame(
    decoded: RGBA8Framebuffer,
    frame: FrameControl,
    canvasW: Int,
    canvas: inout [UInt8]
  ) {
    for y in 0..<frame.height {
      let dstY = frame.yOffset + y
      for x in 0..<frame.width {
        let dstX = frame.xOffset + x
        let srcBase = (y * frame.width + x) * 4
        let dstBase = (dstY * canvasW + dstX) * 4
        let sr = decoded.bytes[srcBase]
        let sg = decoded.bytes[srcBase + 1]
        let sb = decoded.bytes[srcBase + 2]
        let sa = decoded.bytes[srcBase + 3]

        if frame.blendOp == 0 || sa == 255 {
          canvas[dstBase] = sr
          canvas[dstBase + 1] = sg
          canvas[dstBase + 2] = sb
          canvas[dstBase + 3] = sa
        } else if sa == 0 {
          continue
        } else {
          let da = canvas[dstBase + 3]
          if da == 0 {
            canvas[dstBase] = sr
            canvas[dstBase + 1] = sg
            canvas[dstBase + 2] = sb
            canvas[dstBase + 3] = sa
          } else {
            let saF = Float(sa) / 255.0
            let daF = Float(da) / 255.0
            let invSa = 1.0 - saF
            let outAF = saF + daF * invSa
            let invOutA = 1.0 / outAF
            let outR = (Float(sr) * saF + Float(canvas[dstBase]) * daF * invSa) * invOutA
            let outG = (Float(sg) * saF + Float(canvas[dstBase + 1]) * daF * invSa) * invOutA
            let outB = (Float(sb) * saF + Float(canvas[dstBase + 2]) * daF * invSa) * invOutA
            canvas[dstBase] = clampByte(outR)
            canvas[dstBase + 1] = clampByte(outG)
            canvas[dstBase + 2] = clampByte(outB)
            canvas[dstBase + 3] = clampByte(outAF * 255.0)
          }
        }
      }
    }
  }

  private static func applyDisposal(
    disposeOp: UInt8,
    frame: FrameControl,
    canvasW: Int,
    previousCanvas: [UInt8]?,
    canvas: inout [UInt8]
  ) {
    if disposeOp == 1 {
      for y in frame.yOffset..<(frame.yOffset + frame.height) {
        for x in frame.xOffset..<(frame.xOffset + frame.width) {
          let base = (y * canvasW + x) * 4
          canvas[base] = 0
          canvas[base + 1] = 0
          canvas[base + 2] = 0
          canvas[base + 3] = 0
        }
      }
    } else if disposeOp == 2, let previousCanvas {
      canvas = previousCanvas
    }
  }

  private static func decodeStaticPNG(_ bytes: [UInt8]) throws(ImageError) -> RGBA8Framebuffer {
    do {
      return try PNGCodec.decode(bytes)
    } catch {
      throw .corruptData("PNG decode failed: \(error)")
    }
  }

  private static func appendChunk(type: [UInt8], data: [UInt8], to out: inout [UInt8]) {
    appendUInt32BE(UInt32(data.count), to: &out)
    let crcStart = out.count
    out.append(contentsOf: type)
    out.append(contentsOf: data)
    let crc = PNGCodec.crc32(out[crcStart..<out.count])
    appendUInt32BE(crc, to: &out)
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

  private static func readUInt16BE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
    (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
  }

  private static func clampByte(_ value: Float) -> UInt8 {
    guard value.isFinite else { return 0 }
    if value <= 0 { return 0 }
    if value >= 255 { return 255 }
    return UInt8(value + 0.5)
  }
}
