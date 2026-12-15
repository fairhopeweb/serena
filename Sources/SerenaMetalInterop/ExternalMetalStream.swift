#if os(macOS) && SerenaMetal
  internal import IOSurface
  internal import Metal
  internal import SerenaCore
  internal import SerenaMetal
  public import SerenaRender
  private import Synchronization

  /// Before overwriting a published slot, wait for this event to reach this value. Each slot has
  /// its own timeline. The current slot stays readable until superseded or unregistered.
  public struct ExternalMetalCompletion: Sendable {
    public let event: ExternalMetalEventHandle
    public let value: UInt64
  }

  /// Publishing holds one reference. Each command buffer sampling this slot holds another.
  /// The last release returns the slot to the producer, even if every renderer skipped it.
  private final class Slot: MetalExternalSlot {
    private struct References: Sendable {
      var count = 0
      var generation: UInt64 = 0
      var event: ExternalMetalEventHandle?
      var value: UInt64 = 0
    }

    private let references = Mutex(References())
    let texture: ExternalMetalTextureHandle
    let completion: ExternalMetalEventHandle

    init(texture: ExternalMetalTextureHandle, completion: ExternalMetalEventHandle) {
      self.texture = texture
      self.completion = completion
    }

    var textureObject: AnyObject { texture.texture.object }
    var waitEventObject: AnyObject? { references.withLock { $0.event?.event } }
    var waitValue: UInt64 { references.withLock { $0.value } }

    func publish(event: ExternalMetalEventHandle, value: UInt64) -> ExternalMetalCompletion? {
      references.withLock { refs in
        guard refs.count == 0, refs.generation < UInt64.max else { return nil }
        refs.generation += 1
        refs.event = event
        refs.value = value
        refs.count = 1
        return ExternalMetalCompletion(event: completion, value: refs.generation)
      }
    }

    func beginRead() {
      references.withLock { $0.count += 1 }
    }

    func finishRead() {
      references.withLock { refs in
        refs.count -= 1
        if refs.count == 0 {
          refs.event = nil
          completion.event.signaledValue = refs.generation
        }
      }
    }
  }

  private final class Stream: MetalExternalSource {
    private enum State: Sendable {
      case open(Slot?)
      case closed
    }

    let slots: [Slot]
    private let state = Mutex<State>(.open(nil))

    init(slots: [Slot]) { self.slots = slots }

    func publish(
      entry: ExternalTexture, slot: Int, waitEvent: ExternalMetalEventHandle, waitValue: UInt64
    ) -> ExternalMetalCompletion? {
      guard slots.indices.contains(slot),
        !slots.contains(where: { $0.completion.event === waitEvent.event })
      else { return nil }
      return state.withLock { state in
        guard case .open(let prior) = state,
          let completion = slots[slot].publish(event: waitEvent, value: waitValue)
        else { return nil }
        entry.advanceRevision()
        state = .open(slots[slot])
        prior?.finishRead()
        return completion
      }
    }

    func acquire() -> (any MetalExternalSlot)? {
      state.withLock { state in
        guard case .open(let slot) = state else { return nil }
        slot?.beginRead()
        return slot
      }
    }

    func retire() {
      state.withLock { state in
        if case .open(let slot) = state { slot?.finishRead() }
        state = .closed
      }
    }
  }

  /// Different Metal texture objects can expose the same writable storage.
  private enum MetalBacking: Hashable {
    case object(ObjectIdentifier)
    case surface(UInt32)

    init(_ texture: any MTLTexture) {
      var root = texture
      while let parent = root.parent { root = parent }
      if let surface = root.iosurface {
        self = .surface(IOSurfaceGetID(surface))
      } else if let buffer = root.buffer {
        self = .object(ObjectIdentifier(buffer))
      } else {
        self = .object(ObjectIdentifier(root))
      }
    }
  }

  extension ExternalTextureRegistry {
    /// Registers distinct, nonaliasing slots on the default device. Each slot must be sampleable
    /// as a single-sample 2D texture with the supplied format and dimensions. Views of one
    /// texture, buffer or IOSurface cannot occupy separate slots. The producer is responsible
    /// for avoiding overlapping heap allocations and aliasing across registrations.
    public func register(
      descriptor: ExternalTextureDescriptor, textures: [ExternalMetalTextureHandle],
      fallback: ExternalTextureFallback? = nil
    ) throws(ExternalTextureError) -> ExternalTextureID {
      guard let device = MTLCreateSystemDefaultDevice() else { throw .deviceUnavailable }
      try descriptor.validate(maxDimension: MetalContext.maxTextureDimension2D(on: device))
      var slots: [Slot] = []
      var seen: Set<MetalBacking> = []
      for handle in textures {
        guard let texture = handle.texture.object as? any MTLTexture,
          texture.device === device, texture.width == descriptor.width,
          texture.height == descriptor.height, texture.sampleCount == 1,
          texture.pixelFormat == descriptor.pixelFormat.native,
          !texture.isFramebufferOnly,
          seen.insert(MetalBacking(texture)).inserted
        else { throw .incompatibleTexture }
        guard let shared = device.makeSharedEvent(),
          let event = ExternalMetalEventHandle(retaining: shared)
        else { throw .deviceUnavailable }
        slots.append(Slot(texture: handle, completion: event))
      }
      guard !slots.isEmpty else { throw .incompatibleTexture }
      return insert(descriptor: descriptor, resource: Stream(slots: slots), fallback: fallback)
    }

    /// Creates a shader-readable Metal view of each distinct, single-plane IOSurface. No pixels
    /// move through the CPU. The producer may keep its own render-target views of these surfaces.
    public func register(
      descriptor: ExternalTextureDescriptor, surfaces: [ExternalIOSurfaceHandle],
      fallback: ExternalTextureFallback? = nil
    ) throws(ExternalTextureError) -> ExternalTextureID {
      guard let device = MTLCreateSystemDefaultDevice() else { throw .deviceUnavailable }
      try descriptor.validate(maxDimension: MetalContext.maxTextureDimension2D(on: device))
      let layout = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: descriptor.pixelFormat.native,
        width: descriptor.width, height: descriptor.height, mipmapped: false)
      layout.storageMode = .shared
      layout.usage = .shaderRead
      var seen: Set<UInt32> = []
      var textures: [ExternalMetalTextureHandle] = []
      for handle in surfaces {
        let surface = handle.surface
        guard surface.width == descriptor.width, surface.height == descriptor.height,
          surface.planeCount == 0, surface.bytesPerElement == descriptor.pixelFormat.bytesPerPixel,
          seen.insert(surface.surfaceID).inserted,
          let texture = handle.makeTexture(device: device, layout: layout),
          let slot = ExternalMetalTextureHandle(retaining: texture)
        else { throw .incompatibleTexture }
        textures.append(slot)
      }
      return try register(descriptor: descriptor, textures: textures, fallback: fallback)
    }

    /// Publishes after committing the producer command buffer that signals waitEvent. The render
    /// queue waits on that event before sampling. Returns nil for invalid or still-busy slots.
    /// Publish a different slot or unregister to release the current one. An unsampled frame can
    /// be returned immediately, so keep producer writes ordered on the producer's own queue.
    public func publish(
      id: ExternalTextureID, slot: Int, waitEvent: ExternalMetalEventHandle, waitValue: UInt64
    ) -> ExternalMetalCompletion? {
      guard let entry = texture(id), let source = entry.resource as? Stream,
        let result = source.publish(
          entry: entry, slot: slot, waitEvent: waitEvent, waitValue: waitValue)
      else { return nil }
      entry.wake.notify()
      return result
    }
  }

  extension ExternalIOSurfaceHandle {
    /// IOSurface and its Core Foundation reference are toll-free bridged. The handle retains
    /// the object through creation and Metal retains its backing for the texture's lifetime.
    @safe fileprivate func makeTexture(
      device: any MTLDevice, layout: MTLTextureDescriptor
    ) -> (any MTLTexture)? {
      let backing = unsafe unsafeBitCast(surface, to: IOSurfaceRef.self)
      return device.makeTexture(descriptor: layout, iosurface: backing, plane: 0)
    }
  }

  extension ExternalTextureDescriptor.PixelFormat {
    fileprivate var native: MTLPixelFormat {
      switch self {
      case .bgra8Unorm: .bgra8Unorm
      case .bgra8UnormSRGB: .bgra8Unorm_srgb
      case .rgba8Unorm: .rgba8Unorm
      case .rgba8UnormSRGB: .rgba8Unorm_srgb
      case .rgba16Float: .rgba16Float
      }
    }
  }
#endif
