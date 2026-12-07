import SerenaRef
import SerenaRender

#if canImport(CSerenaMetal)
  internal import CSerenaMetal
#endif

/// `@safe` owned `MTLStorageModeShared` buffer supporting zero-copy CPU writes/reads.
@safe
internal final class MetalOwnedBuffer: @unchecked Sendable {
  let context: MetalContext
  let handle: MetalBufferHandle
  let byteLength: Int

  init(context: MetalContext, byteLength: Int) throws(MetalError) {
    #if canImport(CSerenaMetal)
      let aligned = max(((byteLength + 15) / 16) * 16, 16)
      guard let raw = unsafe serena_metal_buffer_create_shared(context.device.opaque, aligned)
      else {
        throw .resourceCreationFailed("Failed to allocate shared MTLBuffer (\(aligned) bytes)")
      }
      self.context = context
      self.handle = unsafe MetalBufferHandle(raw)
      self.byteLength = aligned
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  deinit {
    #if canImport(CSerenaMetal)
      unsafe serena_metal_buffer_release(handle.opaque)
    #endif
  }

  func write(offset: Int = 0, bytes: RawSpan) {
    let count = bytes.byteCount
    guard count > 0, offset >= 0, offset + count <= byteLength else { return }
    #if canImport(CSerenaMetal)
      guard let dst = unsafe serena_metal_buffer_contents(handle.opaque) else { return }
      bytes.withUnsafeBytes { raw in
        guard let src = raw.baseAddress else { return }
        unsafe dst.advanced(by: offset).copyMemory(from: src, byteCount: count)
      }
    #endif
  }

  func readBytes(offset: Int = 0, count: Int) -> [UInt8] {
    guard count > 0, offset >= 0, offset + count <= byteLength else { return [] }
    #if canImport(CSerenaMetal)
      guard let src = unsafe serena_metal_buffer_contents(handle.opaque) else { return [] }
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
internal final class MetalOwnedTexture: @unchecked Sendable {
  let context: MetalContext
  let handle: MetalTextureHandle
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
    #if canImport(CSerenaMetal)
      guard
        let raw = unsafe serena_metal_texture_create(
          context.device.opaque,
          UInt32(width),
          UInt32(height),
          format.rawValue,
          usage.rawValue,
          shared ? 1 : 0
        )
      else {
        throw .resourceCreationFailed("Failed to create MTLTexture (\(width)x\(height) \(format))")
      }
      self.context = context
      self.handle = unsafe MetalTextureHandle(raw)
      self.width = width
      self.height = height
      self.format = format
      self.isShared = shared
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  deinit {
    #if canImport(CSerenaMetal)
      unsafe serena_metal_texture_release(handle.opaque)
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
    guard uploadW > 0 && uploadH > 0 else {
      throw .resourceCreationFailed("MTLTexture upload dimensions must be positive")
    }
    guard x >= 0 && y >= 0 && uploadW <= width - x && uploadH <= height - y else {
      throw .resourceCreationFailed(
        "MTLTexture upload rect (\(x),\(y) \(uploadW)x\(uploadH)) exceeds \(width)x\(height)"
      )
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
    guard !priorOv && !reqOv && bytes.count >= requiredBytes else {
      throw .resourceCreationFailed(
        "MTLTexture upload buffer too small: got \(bytes.count), need \(requiredBytes)"
      )
    }
    #if canImport(CSerenaMetal)
      let ok: Int32 = bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return 0 }
        return unsafe serena_metal_texture_upload(
          handle.opaque,
          UInt32(x),
          UInt32(y),
          UInt32(uploadW),
          UInt32(uploadH),
          base,
          bytesPerRow
        )
      }
      guard ok != 0 else {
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
    #if canImport(CSerenaMetal)
      let rowBytes = width * 4
      var out = [UInt8](repeating: 0, count: rowBytes * height)
      let ok: Int32 = out.withUnsafeMutableBytes { raw in
        guard let base = raw.baseAddress else { return 0 }
        return unsafe serena_metal_texture_readback_rgba8(
          context.device.opaque,
          handle.opaque,
          base,
          rowBytes,
          UInt32(width),
          UInt32(height)
        )
      }
      guard ok != 0 else {
        throw .readbackFailed("MTLTexture RGBA8 readback failed (\(width)x\(height))")
      }
      return RGBA8Framebuffer(width: width, height: height, bytes: out)
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }
}

/// `@safe` pool managing persistent Metal GPU resources: unified-memory instance buffer, dummy
/// textures, `RGBA16Float` main/layer targets, `R8Unorm` glyph atlases, `RGBA8Unorm_sRGB` image
/// pages, `RGBA32Uint` Windfoil outline store, and shared `RGBA8Unorm` readback target.
@safe
internal final class MetalResourcePool: @unchecked Sendable {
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
