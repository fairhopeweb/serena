internal import SerenaCore
package import SerenaRender

#if SerenaMetal && canImport(Metal)
  internal import Metal

  extension MetalContext {
    /// Registration and rendering must agree on the active device's supported dimensions.
    package static func maxTextureDimension2D(on object: AnyObject) -> Int {
      guard let device = object as? any MTLDevice else { return 0 }
      return (device.supportsFamily(.apple3) || device.supportsFamily(.metal3)) ? 16_384 : 8_192
    }
  }
#endif

/// One read reservation spans encoding and command completion. The producer cannot mutate
/// this slot or its event while any consumer still owns a reservation.
package protocol MetalExternalSlot: AnyObject, Sendable {
  var textureObject: AnyObject { get }
  var waitEventObject: AnyObject? { get }
  var waitValue: UInt64 { get }
  func finishRead()
}

package protocol MetalExternalSource: ExternalTextureResource {
  func acquire() -> (any MetalExternalSlot)?
}

extension ExternalTextureDescriptor.PixelFormat {
  internal var metalFormat: MetalPixelFormat {
    switch self {
    case .bgra8Unorm: .bgra8Unorm
    case .bgra8UnormSRGB: .bgra8UnormSRGB
    case .rgba8Unorm: .rgba8Unorm
    case .rgba8UnormSRGB: .rgba8UnormSRGB
    case .rgba16Float: .rgba16Float
    }
  }
}

/// Each renderer accounts for its own residency. Cache only slots actually used by this window.
internal final class MetalExternalCache {
  var slots: [ObjectIdentifier: MetalOwnedTexture] = [:]
  var attempted = false
  var active: MetalOwnedTexture?
  var reservation: (any MetalExternalSlot)?

  func prepare(
    _ entry: ExternalTexture, cmd: MetalCommandBuffer, owner: GPUResourceOwner
  ) throws(SerenaGPUError) {
    if let source = entry.resource as? any MetalExternalSource,
      let slot = source.acquire()
    {
      reservation = slot
      #if SerenaMetal && canImport(Metal)
        let key = ObjectIdentifier(slot)
        if let existing = slots[key] {
          active = existing
        } else if let texture = slot.textureObject as? any MTLTexture,
          texture.device === cmd.context.device
        {
          let wrapped = MetalOwnedTexture(
            context: cmd.context, owner: owner, external: texture,
            format: entry.descriptor.pixelFormat.metalFormat)
          slots[key] = wrapped
          active = wrapped
        }
        if active != nil, let event = slot.waitEventObject as? any MTLSharedEvent {
          cmd.commandBuffer.encodeWaitForEvent(event, value: slot.waitValue)
          cmd.commandBuffer.addCompletedHandler { _ in slot.finishRead() }
          return
        }
      #endif
      active = nil
      slot.finishRead()
      reservation = nil
    }
    guard let frame = entry.fallbackFrame() else { return }
    // CPU fallback frames are independent snapshots. Never overwrite an in-flight upload.
    let image = try MetalOwnedTexture(
      context: cmd.context, owner: owner, width: frame.width, height: frame.height,
      format: entry.descriptor.pixelFormat.hardwareSRGB ? .rgba8UnormSRGB : .rgba8Unorm,
      usage: .shaderRead, shared: true)
    try image.upload(
      width: frame.width, height: frame.height, bytes: frame.bytes, bytesPerRow: frame.width * 4)
    active = image
  }
}

extension MetalResourcePool {
  func prepareExternalImages(
    _ instances: Span<GPUInstance>, effects: EffectFrame, cmd: MetalCommandBuffer
  ) throws(SerenaGPUError) {
    for cache in external.values {
      cache.active = nil
      cache.attempted = false
    }
    let maxDim = context.adapterInfo.maxTextureDimension2D
    try effects.visitTextures(in: instances) { id throws(SerenaGPUError) in
      guard external[id]?.attempted != true
      else { return }
      let cache: MetalExternalCache
      if let existing = external[id] {
        cache = existing
      } else {
        cache = MetalExternalCache()
        external[id] = cache
      }
      // Nil, malformed and unavailable frames are also snapshots for this submission.
      cache.attempted = true
      guard let entry = ExternalTextureRegistry.shared.texture(id),
        entry.descriptor.width <= maxDim, entry.descriptor.height <= maxDim
      else {
        cache.slots.removeAll()
        return
      }
      try cache.prepare(entry, cmd: cmd, owner: owner)
    }
    for (id, cache) in external where !cache.attempted { external[id] = nil }
  }

  /// A failed encoding never invokes the command buffer's completion callbacks.
  func finishEncodingExternalImages(committed: Bool) {
    for cache in external.values {
      if !committed { cache.reservation?.finishRead() }
      cache.reservation = nil
    }
  }

  var externalImages: GPUExternalImages<MetalOwnedTexture> {
    var images = GPUExternalImages<MetalOwnedTexture>()
    for cache in external.values {
      if let image = cache.active { images.append(image) }
    }
    return images
  }
}
