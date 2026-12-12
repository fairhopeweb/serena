internal import SerenaCore
internal import SerenaRender

/// `@safe` pool managing persistent Metal GPU resources: unified-memory instance buffer, dummy
/// textures, `RGBA16Float` main/layer targets, `R8Unorm` glyph atlases, `RGBA8Unorm_sRGB` image
/// pages, `RGBA32Uint` Windfoil outline store, and shared `RGBA8Unorm` readback target.
@safe
internal final class MetalResourcePool {
  static let outlineRowWidth = 1_024
  let owner = GPUResourceOwner()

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
  private(set) var instanceBufferRing: [MetalOwnedBuffer?] = [nil, nil, nil]
  private(set) var inFlightCommands: [MetalCommandBuffer?] = [nil, nil, nil]
  private var instanceRingSlot = 0
  var composites: [GPUInstance] = []
  let uploads = [GPUInstanceUpload(), GPUInstanceUpload(), GPUInstanceUpload()]
  private(set) var instanceBytesUploaded = 0
  var scratch: [MetalOwnedTexture] = []
  var layerTargetCache: [UInt64: MetalOwnedTexture] = [:]

  init(context: MetalContext) throws(SerenaGPUError) {
    self.context = context
    self.dummyGlyphTexture = try Self.makeDummyTexture(
      context: context, owner: owner, format: .r8Unorm)
    self.dummyImageTexture = try Self.makeDummyTexture(
      context: context, owner: owner, format: .rgba8UnormSRGB)
    self.dummyOutlineTexture = try Self.makeDummyTexture(
      context: context, owner: owner, format: .rgba32Uint)
  }

  deinit {
    waitAllInFlight()
  }

  func ensureMainLinearTarget(width: Int, height: Int) throws(SerenaGPUError) -> MetalOwnedTexture {
    if let existing = mainLinearTarget, existing.width == width && existing.height == height {
      return existing
    }
    let tex = try MetalOwnedTexture(
      context: context, owner: owner,
      width: width,
      height: height,
      format: .rgba16Float,
      usage: [.renderTarget, .shaderRead],
      shared: false
    )
    mainLinearTarget = tex
    return tex
  }

  func ensureReadbackTarget(width: Int, height: Int) throws(SerenaGPUError) -> MetalOwnedTexture {
    if let existing = readbackTarget, existing.width == width && existing.height == height {
      return existing
    }
    let tex = try MetalOwnedTexture(
      context: context, owner: owner,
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
  ) throws(SerenaGPUError) -> MetalOwnedTexture {
    let format: MetalPixelFormat = srgb ? .rgba8UnormSRGB : .rgba8Unorm
    if let existing = privateOffscreenTarget,
      existing.width == width && existing.height == height && existing.format == format
    {
      return existing
    }
    let tex = try MetalOwnedTexture(
      context: context, owner: owner,
      width: width,
      height: height,
      format: format,
      usage: [.renderTarget, .shaderRead],
      shared: false
    )
    privateOffscreenTarget = tex
    return tex
  }

  func invalidateInstanceUploads(releasingStorage: Bool = false) {
    for upload in uploads { upload.invalidate(releasingStorage: releasingStorage) }
    if releasingStorage { composites.removeAll() }
  }

  func uploadInstancesWithSlot(
    _ instances: Span<GPUInstance>, composites: borrowing [GPUInstance] = .init()
  ) throws(SerenaGPUError) -> (buffer: MetalOwnedBuffer, slot: Int, records: [GPUInstance]) {
    let size = max((instances.count + composites.count) * MemoryLayout<GPUInstance>.stride, 128)
    let (buf, slot) = try ensureInstanceBuffer(minBytes: size)
    let upload = uploads[slot]
    instanceBytesUploaded = upload.upload(instances, composites: composites) { offset, bytes in
      buf.write(offset: offset, bytes: bytes)
    }
    return (buf, slot, upload.instances)
  }

  func markSlotInFlight(
    _ slot: Int, commandBuffer: MetalCommandBuffer, layerPlan: LayerFramePlan = .empty
  ) {
    guard slot >= 0 && slot < inFlightCommands.count else { return }
    let active = layerPlan.layerTargetsToKeep(including: [])
    commandBuffer.submission = GPUFrameResources(
      layers: layerTargetCache.filter { active.contains($0.key) },
      glyphs: glyphTextures, images: imageTextures, outline: outlineTexture,
      main: mainLinearTarget, instance: instanceBufferRing[slot], scratch: scratch)
    inFlightCommands[slot] = commandBuffer
  }

  func clearSlotInFlight(_ slot: Int) {
    guard slot >= 0 && slot < inFlightCommands.count else { return }
    inFlightCommands[slot] = nil
    // Synchronously completed frames can reuse their warm slot immediately.
    instanceRingSlot = slot
  }

  func releaseFrameTargets() {
    invalidateInstanceUploads(releasingStorage: true)
    mainLinearTarget = nil
    readbackTarget = nil
    privateOffscreenTarget = nil
    for index in instanceBufferRing.indices { instanceBufferRing[index] = nil }
  }

  func waitAllInFlight(
    complete: (MetalCommandBuffer) throws -> Void = { try $0.waitUntilCompleted() }
  ) {
    for idx in inFlightCommands.indices {
      if let cmd = inFlightCommands[idx] {
        do {
          try complete(cmd)
        } catch {
          invalidateInstanceUploads()
        }
        inFlightCommands[idx] = nil
      }
    }
  }

  private func ensureInstanceBuffer(
    minBytes: Int
  ) throws(SerenaGPUError) -> (buffer: MetalOwnedBuffer, slot: Int) {
    let slot = instanceRingSlot
    instanceRingSlot = (slot + 1) % instanceBufferRing.count
    if let old = inFlightCommands[slot] {
      defer { inFlightCommands[slot] = nil }
      do {
        try old.waitUntilCompleted()
      } catch {
        invalidateInstanceUploads()
        throw error
      }
    }
    if let existing = instanceBufferRing[slot], existing.byteLength >= minBytes {
      return (existing, slot)
    }
    let prevCap = instanceBufferRing[slot]?.byteLength ?? 16_384
    let nextCap = max(minBytes, prevCap * 2)
    let created = try MetalOwnedBuffer(context: context, owner: owner, byteLength: nextCap)
    uploads[slot].invalidate()
    instanceBufferRing[slot] = created
    return (created, slot)
  }

  private static func makeDummyTexture(
    context: MetalContext,
    owner: GPUResourceOwner,
    format: MetalPixelFormat
  ) throws(SerenaGPUError) -> MetalOwnedTexture {
    let tex = try MetalOwnedTexture(
      context: context, owner: owner,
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

extension MetalResourcePool {
  func inventory() -> GPUResourceInventory {
    var result = GPUResourceInventory(ownerID: owner.id)
    let pool = GPUFrameResources<MetalOwnedTexture, MetalOwnedBuffer>(
      layers: layerTargetCache, glyphs: glyphTextures, images: imageTextures,
      outline: outlineTexture, main: mainLinearTarget, instance: nil, scratch: scratch)
    pool.record(in: &result, inFlight: false)
    for buffer in instanceBufferRing { result.record(buffer) }
    result.record(dummyGlyphTexture)
    result.record(dummyImageTexture)
    result.record(dummyOutlineTexture)
    result.record(readbackTarget)
    result.record(privateOffscreenTarget)
    for command in inFlightCommands {
      command?.submission?.record(in: &result, inFlight: true)
    }
    return result
  }
}
