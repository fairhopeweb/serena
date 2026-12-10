// MARK: - Binary Read/Write Primitives

internal enum AudioBinaryIO {
  static func matchesASCII(_ bytes: [UInt8], at offset: Int, _ ascii: String) -> Bool {
    let utf8 = ascii.utf8
    let count = utf8.count
    guard offset >= 0, offset <= bytes.count - count else { return false }
    var idx = offset
    for byte in utf8 {
      if bytes[idx] != byte { return false }
      idx += 1
    }
    return true
  }

  static func readUInt16LE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
    UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
  }

  static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | (UInt32(bytes[offset + 1]) << 8)
      | (UInt32(bytes[offset + 2]) << 16)
      | (UInt32(bytes[offset + 3]) << 24)
  }

  static func readUInt16BE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
    (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
  }

  static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24)
      | (UInt32(bytes[offset + 1]) << 16)
      | (UInt32(bytes[offset + 2]) << 8)
      | UInt32(bytes[offset + 3])
  }

  static func readUInt64BE(_ bytes: [UInt8], at offset: Int) -> UInt64 {
    (UInt64(readUInt32BE(bytes, at: offset)) << 32)
      | UInt64(readUInt32BE(bytes, at: offset + 4))
  }

  static func appendUInt16LE(_ value: UInt16, to out: inout [UInt8]) {
    out.append(UInt8(truncatingIfNeeded: value))
    out.append(UInt8(truncatingIfNeeded: value >> 8))
  }

  static func appendUInt32LE(_ value: UInt32, to out: inout [UInt8]) {
    out.append(UInt8(truncatingIfNeeded: value))
    out.append(UInt8(truncatingIfNeeded: value >> 8))
    out.append(UInt8(truncatingIfNeeded: value >> 16))
    out.append(UInt8(truncatingIfNeeded: value >> 24))
  }

  static func appendASCII(_ ascii: String, to out: inout [UInt8]) {
    out.append(contentsOf: ascii.utf8)
  }
}

// MARK: - Pure-Swift RIFF WAV Codec

internal enum WAVCodec {
  private struct FormatChunk {
    var formatTag: UInt16
    var channels: Int
    var sampleRate: Int
    var blockAlign: Int
    var bitsPerSample: Int
  }

  static func decode(_ bytes: [UInt8]) throws(AudioCodecError) -> AudioClip {
    guard bytes.count >= 12 else { throw .truncatedHeader }
    guard
      AudioBinaryIO.matchesASCII(bytes, at: 0, "RIFF"),
      AudioBinaryIO.matchesASCII(bytes, at: 8, "WAVE")
    else {
      throw .invalidSignature
    }
    var fmt: FormatChunk?
    var dataRange: Range<Int>?
    var cursor = 12
    while cursor <= bytes.count - 8 {
      let chunkSize = Int(AudioBinaryIO.readUInt32LE(bytes, at: cursor + 4))
      let payloadStart = cursor + 8
      let (payloadEnd, endOverflow) = payloadStart.addingReportingOverflow(chunkSize)
      guard !endOverflow, payloadEnd >= payloadStart, payloadEnd <= bytes.count else {
        throw .corruptChunkSize
      }
      if AudioBinaryIO.matchesASCII(bytes, at: cursor, "fmt ") {
        fmt = try parseFormatChunk(bytes, start: payloadStart, size: chunkSize)
      } else if AudioBinaryIO.matchesASCII(bytes, at: cursor, "data") {
        dataRange = payloadStart..<payloadEnd
      }
      let pad = chunkSize & 1
      let (nextCursor, nextOverflow) = payloadEnd.addingReportingOverflow(pad)
      if nextOverflow || nextCursor > bytes.count {
        break
      }
      cursor = nextCursor
    }
    guard let format = fmt else { throw .missingChunk("fmt ") }
    guard let range = dataRange else { throw .missingChunk("data") }
    let samples = try decodeSamples(bytes, range: range, format: format)
    return AudioClip(sampleRate: format.sampleRate, channelCount: format.channels, samples: samples)
  }

  private static func parseFormatChunk(
    _ bytes: [UInt8],
    start: Int,
    size: Int
  ) throws(AudioCodecError) -> FormatChunk {
    guard size >= 16 else { throw .corruptChunkSize }
    var tag = AudioBinaryIO.readUInt16LE(bytes, at: start)
    let channels = Int(AudioBinaryIO.readUInt16LE(bytes, at: start + 2))
    let sampleRate = Int(AudioBinaryIO.readUInt32LE(bytes, at: start + 4))
    let blockAlign = Int(AudioBinaryIO.readUInt16LE(bytes, at: start + 12))
    let bitsPerSample = Int(AudioBinaryIO.readUInt16LE(bytes, at: start + 14))
    if tag == 0xFFFE {
      guard size >= 40 else { throw .corruptChunkSize }
      tag = AudioBinaryIO.readUInt16LE(bytes, at: start + 24)
    }
    guard tag == 1 || tag == 3 else { throw .unsupportedFormat(tag) }
    guard channels >= 1 && channels <= AudioClip.maxChannelCount else {
      throw .invalidChannelCount(channels)
    }
    guard sampleRate >= 1 && sampleRate <= AudioClip.maxSampleRate else {
      throw .invalidSampleRate(sampleRate)
    }
    let validDepth =
      (tag == 1
        && (bitsPerSample == 8 || bitsPerSample == 16
          || bitsPerSample == 24 || bitsPerSample == 32))
      || (tag == 3 && bitsPerSample == 32)
    guard validDepth else { throw .unsupportedBitDepth(bitsPerSample) }
    let expectedAlign = channels * (bitsPerSample / 8)
    guard blockAlign == expectedAlign, blockAlign > 0 else { throw .corruptChunkSize }
    return FormatChunk(
      formatTag: tag,
      channels: channels,
      sampleRate: sampleRate,
      blockAlign: blockAlign,
      bitsPerSample: bitsPerSample
    )
  }

  private static func decodeSamples(
    _ bytes: [UInt8],
    range: Range<Int>,
    format: FormatChunk
  ) throws(AudioCodecError) -> [Float] {
    let dataBytes = range.count
    guard dataBytes % format.blockAlign == 0 else { throw .corruptChunkSize }
    let bytesPerSample = format.bitsPerSample / 8
    let sampleCount = dataBytes / bytesPerSample
    guard sampleCount <= AudioClip.maxDecodedSampleCount else {
      throw .exceedsByteLimit(AudioClip.maxDecodedByteCount)
    }
    var out: [Float] = []
    out.reserveCapacity(sampleCount)
    var pos = range.lowerBound
    for _ in 0..<sampleCount {
      let sample: Float
      if format.formatTag == 3 {
        let raw = Float(bitPattern: AudioBinaryIO.readUInt32LE(bytes, at: pos))
        sample = raw.isFinite ? min(max(raw, -1.0), 1.0) : 0.0
      } else {
        switch format.bitsPerSample {
        case 8:
          sample = (Float(bytes[pos]) - 128.0) / 128.0
        case 16:
          let v = Int16(bitPattern: AudioBinaryIO.readUInt16LE(bytes, at: pos))
          sample = Float(v) / 32_768.0
        case 24:
          let b0 = UInt32(bytes[pos])
          let b1 = UInt32(bytes[pos + 1]) << 8
          let b2 = UInt32(bytes[pos + 2]) << 16
          let raw = b0 | b1 | b2
          let signed = (raw & 0x0080_0000) != 0 ? Int32(bitPattern: raw | 0xFF00_0000) : Int32(raw)
          sample = Float(signed) / 8_388_608.0
        default:
          let v = Int32(bitPattern: AudioBinaryIO.readUInt32LE(bytes, at: pos))
          sample = Float(Double(v) / 2_147_483_648.0)
        }
      }
      out.append(sample)
      pos += bytesPerSample
    }
    return out
  }

  static func encode(_ clip: AudioClip, bitDepth: AudioBitDepth) -> [UInt8] {
    let bytesPerSample = bitDepth.bitsPerSample / 8
    let blockAlign = clip.channelCount * bytesPerSample
    let byteRate = clip.sampleRate * blockAlign
    let dataSize = clip.samples.count * bytesPerSample
    var out: [UInt8] = []
    out.reserveCapacity(44 + dataSize)
    AudioBinaryIO.appendASCII("RIFF", to: &out)
    AudioBinaryIO.appendUInt32LE(UInt32(truncatingIfNeeded: 36 + dataSize), to: &out)
    AudioBinaryIO.appendASCII("WAVE", to: &out)
    AudioBinaryIO.appendASCII("fmt ", to: &out)
    AudioBinaryIO.appendUInt32LE(16, to: &out)
    AudioBinaryIO.appendUInt16LE(bitDepth.formatTag, to: &out)
    AudioBinaryIO.appendUInt16LE(UInt16(clip.channelCount), to: &out)
    AudioBinaryIO.appendUInt32LE(UInt32(clip.sampleRate), to: &out)
    AudioBinaryIO.appendUInt32LE(UInt32(byteRate), to: &out)
    AudioBinaryIO.appendUInt16LE(UInt16(blockAlign), to: &out)
    AudioBinaryIO.appendUInt16LE(UInt16(bitDepth.bitsPerSample), to: &out)
    AudioBinaryIO.appendASCII("data", to: &out)
    AudioBinaryIO.appendUInt32LE(UInt32(truncatingIfNeeded: dataSize), to: &out)
    encodeSamples(clip.samples, bitDepth: bitDepth, to: &out)
    return out
  }

  private static func encodeSamples(
    _ samples: [Float],
    bitDepth: AudioBitDepth,
    to out: inout [UInt8]
  ) {
    for raw in samples {
      let s = raw.isFinite ? min(max(raw, -1.0), 1.0) : 0.0
      switch bitDepth {
      case .pcm8:
        let v = Int((Double(s) * 128.0 + 128.0).rounded())
        out.append(UInt8(min(max(v, 0), 255)))
      case .pcm16:
        let scaled = Int((Double(s) * 32_767.0).rounded())
        let clamped = Int16(min(max(scaled, Int(Int16.min)), Int(Int16.max)))
        AudioBinaryIO.appendUInt16LE(UInt16(bitPattern: clamped), to: &out)
      case .pcm24:
        let scaled = Int32((Double(s) * 8_388_607.0).rounded())
        let clamped = min(max(scaled, -8_388_608), 8_388_607)
        let bits = UInt32(bitPattern: clamped)
        out.append(UInt8(truncatingIfNeeded: bits))
        out.append(UInt8(truncatingIfNeeded: bits >> 8))
        out.append(UInt8(truncatingIfNeeded: bits >> 16))
      case .pcm32:
        let scaled = (Double(s) * 2_147_483_647.0).rounded()
        let clamped = Int32(min(max(scaled, Double(Int32.min)), Double(Int32.max)))
        AudioBinaryIO.appendUInt32LE(UInt32(bitPattern: clamped), to: &out)
      case .float32:
        AudioBinaryIO.appendUInt32LE(s.bitPattern, to: &out)
      }
    }
  }
}

// MARK: - Pure-Swift AIFF Codec

internal enum AIFFCodec {
  private struct CommChunk {
    var channels: Int
    var numFrames: Int
    var bitsPerSample: Int
    var sampleRate: Int
  }

  static func decode(_ bytes: [UInt8]) throws(AudioCodecError) -> AudioClip {
    guard bytes.count >= 12 else { throw .truncatedHeader }
    guard
      AudioBinaryIO.matchesASCII(bytes, at: 0, "FORM"),
      AudioBinaryIO.matchesASCII(bytes, at: 8, "AIFF")
    else {
      throw .invalidSignature
    }
    var comm: CommChunk?
    var ssndRange: Range<Int>?
    var cursor = 12
    while cursor <= bytes.count - 8 {
      let chunkSize = Int(AudioBinaryIO.readUInt32BE(bytes, at: cursor + 4))
      let payloadStart = cursor + 8
      let (payloadEnd, overflow) = payloadStart.addingReportingOverflow(chunkSize)
      guard !overflow, payloadEnd >= payloadStart, payloadEnd <= bytes.count else {
        throw .corruptChunkSize
      }
      if AudioBinaryIO.matchesASCII(bytes, at: cursor, "COMM") {
        comm = try parseCommChunk(bytes, start: payloadStart, size: chunkSize)
      } else if AudioBinaryIO.matchesASCII(bytes, at: cursor, "SSND") {
        ssndRange = payloadStart..<payloadEnd
      }
      let pad = chunkSize & 1
      let (nextCursor, nextOverflow) = payloadEnd.addingReportingOverflow(pad)
      if nextOverflow || nextCursor > bytes.count {
        break
      }
      cursor = nextCursor
    }
    guard let info = comm else { throw .missingChunk("COMM") }
    guard let ssnd = ssndRange else { throw .missingChunk("SSND") }
    let samples = try decodeSSND(bytes, range: ssnd, comm: info)
    return AudioClip(sampleRate: info.sampleRate, channelCount: info.channels, samples: samples)
  }

  private static func parseCommChunk(
    _ bytes: [UInt8],
    start: Int,
    size: Int
  ) throws(AudioCodecError) -> CommChunk {
    guard size >= 18 else { throw .corruptChunkSize }
    let channels = Int(Int16(bitPattern: AudioBinaryIO.readUInt16BE(bytes, at: start)))
    let numFramesU32 = AudioBinaryIO.readUInt32BE(bytes, at: start + 2)
    let bitsPerSample = Int(Int16(bitPattern: AudioBinaryIO.readUInt16BE(bytes, at: start + 6)))
    guard channels >= 1 && channels <= AudioClip.maxChannelCount else {
      throw .invalidChannelCount(channels)
    }
    guard
      bitsPerSample == 8 || bitsPerSample == 16 || bitsPerSample == 24 || bitsPerSample == 32
    else {
      throw .unsupportedBitDepth(bitsPerSample)
    }
    let rateDouble = decodeExtended80(bytes, at: start + 8)
    guard
      rateDouble.isFinite,
      rateDouble >= 1.0,
      rateDouble <= Double(AudioClip.maxSampleRate)
    else {
      throw .invalidSampleRate(rateDouble.isFinite ? Int(rateDouble) : 0)
    }
    return CommChunk(
      channels: channels,
      numFrames: Int(numFramesU32),
      bitsPerSample: bitsPerSample,
      sampleRate: Int(rateDouble.rounded())
    )
  }

  private static func decodeExtended80(_ bytes: [UInt8], at offset: Int) -> Double {
    let hi = AudioBinaryIO.readUInt16BE(bytes, at: offset)
    let isNegative = (hi & 0x8000) != 0
    let exponent = Int(hi & 0x7FFF)
    let mantissa = AudioBinaryIO.readUInt64BE(bytes, at: offset + 2)
    if exponent == 0 && mantissa == 0 {
      return 0.0
    }
    if exponent == 0x7FFF || isNegative {
      return .nan
    }
    let unbiased = exponent - 16_383
    guard unbiased >= 0 && unbiased <= 30 else {
      return .nan
    }
    return Double(sign: .plus, exponent: unbiased - 63, significand: Double(mantissa))
  }

  private static func decodeSSND(
    _ bytes: [UInt8],
    range: Range<Int>,
    comm: CommChunk
  ) throws(AudioCodecError) -> [Float] {
    guard range.count >= 8 else { throw .corruptChunkSize }
    let dataOffset = Int(AudioBinaryIO.readUInt32BE(bytes, at: range.lowerBound))
    let (pcmStart, startOverflow) = (range.lowerBound + 8).addingReportingOverflow(dataOffset)
    guard !startOverflow, pcmStart <= range.upperBound else { throw .corruptChunkSize }
    let (sampleCount, sampleOverflow) = comm.numFrames.multipliedReportingOverflow(
      by: comm.channels
    )
    guard !sampleOverflow else { throw .corruptChunkSize }
    guard sampleCount <= AudioClip.maxDecodedSampleCount else {
      throw .exceedsByteLimit(AudioClip.maxDecodedByteCount)
    }
    let bytesPerSample = comm.bitsPerSample / 8
    let (requiredBytes, byteOverflow) = sampleCount.multipliedReportingOverflow(by: bytesPerSample)
    guard !byteOverflow, requiredBytes <= range.upperBound - pcmStart else {
      throw .corruptChunkSize
    }
    var out: [Float] = []
    out.reserveCapacity(sampleCount)
    var pos = pcmStart
    for _ in 0..<sampleCount {
      let sample: Float
      switch comm.bitsPerSample {
      case 8:
        sample = Float(Int8(bitPattern: bytes[pos])) / 128.0
      case 16:
        let v = Int16(bitPattern: AudioBinaryIO.readUInt16BE(bytes, at: pos))
        sample = Float(v) / 32_768.0
      case 24:
        let b0 = UInt32(bytes[pos]) << 16
        let b1 = UInt32(bytes[pos + 1]) << 8
        let b2 = UInt32(bytes[pos + 2])
        let raw = b0 | b1 | b2
        let signed = (raw & 0x0080_0000) != 0 ? Int32(bitPattern: raw | 0xFF00_0000) : Int32(raw)
        sample = Float(signed) / 8_388_608.0
      default:
        let v = Int32(bitPattern: AudioBinaryIO.readUInt32BE(bytes, at: pos))
        sample = Float(Double(v) / 2_147_483_648.0)
      }
      out.append(sample)
      pos += bytesPerSample
    }
    return out
  }
}
