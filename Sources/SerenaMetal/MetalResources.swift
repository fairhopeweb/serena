import SerenaRef
import SerenaRender

#if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
  internal import Metal
#endif

/// `@safe` wrapper isolating a thread-safe immutable `MTLBuffer` reference.
@safe
internal struct MetalBufferRef: @unchecked Sendable {
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    let raw: any MTLBuffer

    init(_ raw: any MTLBuffer) {
      self.raw = raw
    }
  #endif
}

/// `@safe` wrapper isolating a thread-safe immutable `MTLTexture` reference.
@safe
internal struct MetalTextureRef: @unchecked Sendable {
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    let raw: any MTLTexture

    init(_ raw: any MTLTexture) {
      self.raw = raw
    }
  #endif
}

/// `@safe` owned `MTLStorageModeShared` buffer supporting zero-copy CPU writes and reads.
@safe
internal final class MetalOwnedBuffer: Sendable {
  let context: MetalContext
  let buffer: MetalBufferRef
  let byteLength: Int

  init(context: MetalContext, byteLength: Int) throws(MetalError) {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard byteLength >= 0 && byteLength <= Int.max - 15 else {
        throw .resourceCreationFailed("Invalid shared MTLBuffer byteLength (\(byteLength))")
      }
      let aligned = max(((byteLength + 15) / 16) * 16, 16)
      guard let created = context.device.makeBuffer(length: aligned, options: .storageModeShared)
      else {
        throw .resourceCreationFailed("Failed to allocate shared MTLBuffer (\(aligned) bytes)")
      }
      self.context = context
      self.buffer = MetalBufferRef(created)
      self.byteLength = aligned
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func write(offset: Int = 0, bytes: RawSpan) {
    let count = bytes.byteCount
    guard count > 0, offset >= 0, count <= byteLength, offset <= byteLength - count else { return }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      let dst = unsafe buffer.raw.contents()
      bytes.withUnsafeBytes { raw in
        guard let src = raw.baseAddress else { return }
        unsafe dst.advanced(by: offset).copyMemory(from: src, byteCount: count)
      }
    #endif
  }

  func readBytes(offset: Int = 0, count: Int) -> [UInt8] {
    guard count > 0, offset >= 0, count <= byteLength, offset <= byteLength - count else {
      return []
    }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      let src = unsafe buffer.raw.contents()
      var out = [UInt8](repeating: 0, count: count)
      out.withUnsafeMutableBytes { dst in
        guard let dstBase = dst.baseAddress else { return }
        unsafe dstBase.copyMemory(from: src.advanced(by: offset), byteCount: count)
      }
      return out
    #else
      return []
    #endif
  }
}

/// `@safe` owned `MTLTexture` supporting direct shared uploads and unified-memory RGBA8 readback.
@safe
internal final class MetalOwnedTexture: Sendable {
  let context: MetalContext
  let texture: MetalTextureRef
  let width: Int
  let height: Int
  let format: MetalPixelFormat
  let isShared: Bool

  init(
    context: MetalContext,
    width: Int,
    height: Int,
    format: MetalPixelFormat,
    usage: MetalTextureUsage,
    shared: Bool
  ) throws(MetalError) {
    let maxDim = context.adapterInfo.maxTextureDimension2D
    guard width >= 1 && height >= 1 && width <= maxDim && height <= maxDim else {
      throw .resourceCreationFailed(
        "MTLTexture dimensions out of bounds: \(width)x\(height) (max \(maxDim))"
      )
    }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: format.mtlPixelFormat,
        width: width,
        height: height,
        mipmapped: false
      )
      descriptor.usage = usage.mtlTextureUsage
      descriptor.storageMode = shared ? .shared : .private
      guard let created = context.device.makeTexture(descriptor: descriptor) else {
        throw .resourceCreationFailed("Failed to create MTLTexture (\(width)x\(height) \(format))")
      }
      self.context = context
      self.texture = MetalTextureRef(created)
      self.width = width
      self.height = height
      self.format = format
      self.isShared = shared
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func upload(
    x: Int = 0,
    y: Int = 0,
    width uploadW: Int,
    height uploadH: Int,
    bytes: [UInt8],
    bytesPerRow: Int
  ) throws(MetalError) {
    try uploadElements(
      x: x,
      y: y,
      width: uploadW,
      height: uploadH,
      elements: bytes,
      bytesPerRow: bytesPerRow
    )
  }

  func uploadElements<T: BitwiseCopyable>(
    x: Int = 0,
    y: Int = 0,
    width uploadW: Int,
    height uploadH: Int,
    elements: [T],
    bytesPerRow: Int
  ) throws(MetalError) {
    guard uploadW > 0 && uploadH > 0 else {
      throw .resourceCreationFailed("MTLTexture upload dimensions must be positive")
    }
    guard x >= 0 && y >= 0 && uploadW <= width - x && uploadH <= height - y else {
      throw .resourceCreationFailed(
        "MTLTexture upload rect (\(x),\(y) \(uploadW)x\(uploadH)) exceeds \(width)x\(height)"
      )
    }
    guard isShared else {
      throw .resourceCreationFailed("Cannot upload directly into private MTLTexture")
    }
    let bpp = format.bytesPerPixel
    let (minRow, rowOv) = uploadW.multipliedReportingOverflow(by: bpp)
    guard !rowOv && bytesPerRow >= minRow else {
      throw .resourceCreationFailed(
        "MTLTexture upload bytesPerRow \(bytesPerRow) smaller than required \(minRow)"
      )
    }
    let (priorBytes, priorOv) = (uploadH - 1).multipliedReportingOverflow(by: bytesPerRow)
    let (requiredBytes, reqOv) = priorBytes.addingReportingOverflow(minRow)
    let (availableBytes, availOv) = elements.count.multipliedReportingOverflow(
      by: MemoryLayout<T>.stride
    )
    guard !priorOv && !reqOv && !availOv && availableBytes >= requiredBytes else {
      throw .resourceCreationFailed(
        "MTLTexture upload buffer too small: got \(availableBytes), need \(requiredBytes)"
      )
    }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard texture.raw.storageMode != .private else {
        throw .resourceCreationFailed("Cannot upload directly into private MTLTexture")
      }
      let region = MTLRegion(
        origin: MTLOrigin(x: x, y: y, z: 0),
        size: MTLSize(width: uploadW, height: uploadH, depth: 1)
      )
      let copied: Bool = elements.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return false }
        unsafe texture.raw.replace(
          region: region,
          mipmapLevel: 0,
          withBytes: base,
          bytesPerRow: bytesPerRow
        )
        return true
      }
      guard copied else {
        throw .resourceCreationFailed(
          "MTLTexture upload failed (\(uploadW)x\(uploadH) at \(x),\(y))"
        )
      }
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func readbackRGBA8() throws(MetalError) -> RGBA8Framebuffer {
    guard format == .rgba8Unorm || format == .rgba8UnormSRGB else {
      throw .readbackFailed("RGBA8 readback requires rgba8Unorm target, got \(format)")
    }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      let (rowBytes, rowOv) = width.multipliedReportingOverflow(by: 4)
      let (byteCount, totalOv) = rowBytes.multipliedReportingOverflow(by: height)
      guard !rowOv && !totalOv && byteCount > 0 else {
        throw .readbackFailed("MTLTexture RGBA8 readback size overflow (\(width)x\(height))")
      }
      var out = [UInt8](repeating: 0, count: byteCount)
      if texture.raw.storageMode == .shared {
        let region = MTLRegion(
          origin: MTLOrigin(x: 0, y: 0, z: 0),
          size: MTLSize(width: width, height: height, depth: 1)
        )
        out.withUnsafeMutableBytes { raw in
          guard let base = raw.baseAddress else { return }
          unsafe texture.raw.getBytes(
            base,
            bytesPerRow: rowBytes,
            from: region,
            mipmapLevel: 0
          )
        }
        return RGBA8Framebuffer(width: width, height: height, bytes: out)
      }
      try readbackPrivateRGBA8(into: &out, rowBytes: rowBytes)
      return RGBA8Framebuffer(width: width, height: height, bytes: out)
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func readbackRGBA16Float() throws(MetalError) -> [SIMD4<Float>] {
    guard format == .rgba16Float else {
      throw .readbackFailed("RGBA16Float readback requires rgba16Float target, got \(format)")
    }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard texture.raw.storageMode == .shared else {
        throw .readbackFailed("RGBA16Float readback requires shared MTLTexture")
      }
      let (rowBytes, rowOv) = width.multipliedReportingOverflow(by: 8)
      let (pixelCount, pixOv) = width.multipliedReportingOverflow(by: height)
      let (halfCount, halfOv) = pixelCount.multipliedReportingOverflow(by: 4)
      guard !rowOv && !pixOv && !halfOv && pixelCount > 0 else {
        throw .readbackFailed("MTLTexture RGBA16Float readback size overflow")
      }
      var rawHalves = [UInt16](repeating: 0, count: halfCount)
      let region = MTLRegion(
        origin: MTLOrigin(x: 0, y: 0, z: 0),
        size: MTLSize(width: width, height: height, depth: 1)
      )
      rawHalves.withUnsafeMutableBytes { raw in
        guard let base = raw.baseAddress else { return }
        unsafe texture.raw.getBytes(
          base,
          bytesPerRow: rowBytes,
          from: region,
          mipmapLevel: 0
        )
      }
      var pixels: [SIMD4<Float>] = []
      pixels.reserveCapacity(pixelCount)
      for i in 0..<pixelCount {
        let b = i * 4
        pixels.append(
          SIMD4(
            Self.decodeHalf(rawHalves[b]),
            Self.decodeHalf(rawHalves[b + 1]),
            Self.decodeHalf(rawHalves[b + 2]),
            Self.decodeHalf(rawHalves[b + 3])
          )
        )
      }
      return pixels
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    private static func decodeHalf(_ bits: UInt16) -> Float {
      let sign = UInt32(bits & 0x8000) << 16
      let exp = Int((bits >> 10) & 0x1F)
      let frac = UInt32(bits & 0x03FF)
      if exp == 0 {
        if frac == 0 { return Float(bitPattern: sign) }
        var mantissa = frac
        var e = 127 - 14
        while (mantissa & 0x0400) == 0 {
          mantissa <<= 1
          e -= 1
        }
        return Float(bitPattern: sign | (UInt32(e) << 23) | ((mantissa & 0x03FF) << 13))
      }
      if exp == 31 {
        return Float(bitPattern: sign | 0x7F80_0000 | (frac << 13))
      }
      return Float(bitPattern: sign | (UInt32(exp + 112) << 23) | (frac << 13))
    }
  #endif

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    private func readbackPrivateRGBA8(
      into out: inout [UInt8],
      rowBytes: Int
    ) throws(MetalError) {
      guard rowBytes <= Int.max - 255 else {
        throw .readbackFailed("MTLTexture readback stride overflow (\(width)x\(height))")
      }
      let alignedRow = ((rowBytes + 255) / 256) * 256
      let (totalBytes, totalOv) = alignedRow.multipliedReportingOverflow(by: height)
      guard !totalOv && totalBytes > 0 else {
        throw .readbackFailed("MTLTexture readback staging overflow (\(width)x\(height))")
      }
      guard
        let staging = context.device.makeBuffer(length: totalBytes, options: .storageModeShared),
        let cmd = context.commandQueue.makeCommandBuffer(),
        let blit = cmd.makeBlitCommandEncoder()
      else {
        throw .readbackFailed("Failed to allocate Metal readback staging resources")
      }
      blit.copy(
        from: texture.raw,
        sourceSlice: 0,
        sourceLevel: 0,
        sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
        sourceSize: MTLSize(width: width, height: height, depth: 1),
        to: staging,
        destinationOffset: 0,
        destinationBytesPerRow: alignedRow,
        destinationBytesPerImage: totalBytes
      )
      blit.endEncoding()
      cmd.commit()
      cmd.waitUntilCompleted()
      guard cmd.status == .completed else {
        let detail = cmd.error.map { String(describing: $0) } ?? "Command buffer failed"
        throw .readbackFailed("MTLTexture RGBA8 readback failed: \(detail)")
      }
      let src = unsafe staging.contents()
      out.withUnsafeMutableBytes { raw in
        guard let dst = raw.baseAddress else { return }
        for row in 0..<height {
          unsafe dst.advanced(by: row * rowBytes)
            .copyMemory(from: src.advanced(by: row * alignedRow), byteCount: rowBytes)
        }
      }
    }
  #endif
}

/// `@safe` pool managing persistent Metal GPU resources: unified-memory instance buffer, dummy
/// textures, `RGBA16Float` main/layer targets, `R8Unorm` glyph atlases, `RGBA8Unorm_sRGB` image
/// pages, `RGBA32Uint` Windfoil outline store, and shared `RGBA8Unorm` readback target.
@safe
internal final class MetalResourcePool {
  static let outlineRowWidth = 1_024
  static let layerBucketSize = 64

  let context: MetalContext
  let dummyGlyphTexture: MetalOwnedTexture
  let dummyImageTexture: MetalOwnedTexture
  let dummyOutlineTexture: MetalOwnedTexture

  var glyphTextures: [MetalOwnedTexture] = []
  var imageTextures: [MetalOwnedTexture] = []
  var outlineTexture: MetalOwnedTexture?
  var mainLinearTarget: MetalOwnedTexture?
  var readbackTarget: MetalOwnedTexture?
  var privateOffscreenTarget: MetalOwnedTexture?
  private var instanceBufferRing: [MetalOwnedBuffer?] = [nil, nil, nil]
  private var inFlightCommands: [MetalCommandBuffer?] = [nil, nil, nil]
  private var instanceRingSlot = 0
  var layerTargetCache: [UInt64: MetalOwnedTexture] = [:]

  init(context: MetalContext) throws(MetalError) {
    self.context = context
    self.dummyGlyphTexture = try Self.makeDummyTexture(context: context, format: .r8Unorm)
    self.dummyImageTexture = try Self.makeDummyTexture(context: context, format: .rgba8UnormSRGB)
    self.dummyOutlineTexture = try Self.makeDummyTexture(context: context, format: .rgba32Uint)
  }

  deinit {
    waitAllInFlight()
  }

  func ensureMainLinearTarget(width: Int, height: Int) throws(MetalError) -> MetalOwnedTexture {
    if let existing = mainLinearTarget, existing.width == width && existing.height == height {
      return existing
    }
    let tex = try MetalOwnedTexture(
      context: context,
      width: width,
      height: height,
      format: .rgba16Float,
      usage: [.renderTarget, .shaderRead],
      shared: false
    )
    mainLinearTarget = tex
    return tex
  }

  func ensureReadbackTarget(width: Int, height: Int) throws(MetalError) -> MetalOwnedTexture {
    if let existing = readbackTarget, existing.width == width && existing.height == height {
      return existing
    }
    let tex = try MetalOwnedTexture(
      context: context,
      width: width,
      height: height,
      format: .rgba8Unorm,
      usage: [.renderTarget, .shaderRead],
      shared: true
    )
    readbackTarget = tex
    return tex
  }

  func ensurePrivateOffscreenTarget(
    width: Int,
    height: Int,
    srgb: Bool
  ) throws(MetalError) -> MetalOwnedTexture {
    let format: MetalPixelFormat = srgb ? .rgba8UnormSRGB : .rgba8Unorm
    if let existing = privateOffscreenTarget,
      existing.width == width && existing.height == height && existing.format == format
    {
      return existing
    }
    let tex = try MetalOwnedTexture(
      context: context,
      width: width,
      height: height,
      format: format,
      usage: [.renderTarget, .shaderRead],
      shared: false
    )
    privateOffscreenTarget = tex
    return tex
  }

  func uploadInstances(_ instances: [GPUInstance]) throws(MetalError) -> MetalOwnedBuffer {
    try uploadInstancesWithSlot(instances).buffer
  }

  func uploadInstancesWithSlot(
    _ instances: [GPUInstance]
  ) throws(MetalError) -> (buffer: MetalOwnedBuffer, slot: Int) {
    let byteCount = max(instances.count * MemoryLayout<GPUInstance>.stride, 128)
    let (buf, slot) = try ensureInstanceBuffer(minBytes: byteCount)
    if !instances.isEmpty {
      buf.write(offset: 0, bytes: unsafe instances.span.bytes)
    }
    return (buf, slot)
  }

  func uploadInstancesSpan(_ instances: Span<GPUInstance>) throws(MetalError) -> MetalOwnedBuffer {
    let byteCount = max(instances.count * MemoryLayout<GPUInstance>.stride, 128)
    let (buf, _) = try ensureInstanceBuffer(minBytes: byteCount)
    if !instances.isEmpty {
      buf.write(offset: 0, bytes: unsafe instances.bytes)
    }
    return buf
  }

  func markSlotInFlight(_ slot: Int, commandBuffer: MetalCommandBuffer) {
    guard slot >= 0 && slot < inFlightCommands.count else { return }
    inFlightCommands[slot] = commandBuffer
  }

  func clearSlotInFlight(_ slot: Int) {
    guard slot >= 0 && slot < inFlightCommands.count else { return }
    inFlightCommands[slot] = nil
  }

  func waitAllInFlight() {
    for idx in inFlightCommands.indices {
      if let cmd = inFlightCommands[idx] {
        try? cmd.waitUntilCompleted()
        inFlightCommands[idx] = nil
      }
    }
  }

  private func ensureInstanceBuffer(
    minBytes: Int
  ) throws(MetalError) -> (buffer: MetalOwnedBuffer, slot: Int) {
    let slot = instanceRingSlot
    instanceRingSlot = (slot + 1) % instanceBufferRing.count
    if let old = inFlightCommands[slot] {
      try? old.waitUntilCompleted()
      inFlightCommands[slot] = nil
    }
    if let existing = instanceBufferRing[slot], existing.byteLength >= minBytes {
      return (existing, slot)
    }
    let prevCap = instanceBufferRing[slot]?.byteLength ?? 16_384
    let nextCap = max(minBytes, prevCap * 2)
    let created = try MetalOwnedBuffer(context: context, byteLength: nextCap)
    instanceBufferRing[slot] = created
    return (created, slot)
  }

  private static func makeDummyTexture(
    context: MetalContext,
    format: MetalPixelFormat
  ) throws(MetalError) -> MetalOwnedTexture {
    let tex = try MetalOwnedTexture(
      context: context,
      width: 1,
      height: 1,
      format: format,
      usage: [.shaderRead],
      shared: true
    )
    let zeros = [UInt8](repeating: 0, count: format.bytesPerPixel)
    try tex.upload(width: 1, height: 1, bytes: zeros, bytesPerRow: format.bytesPerPixel)
    return tex
  }
}
