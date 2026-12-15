#if os(macOS) && SerenaMetal
  internal import IOSurface
  internal import Metal
  internal import SerenaMetal

  /// Retains a Metal device. The borrowed address is valid for this handle's lifetime.
  public final class ExternalMetalDeviceHandle: Sendable {
    internal let device: any MTLDevice

    /// Uses the system default device, the same selection as the Metal renderer.
    public init?() {
      guard let device = MTLCreateSystemDefaultDevice() else { return nil }
      self.device = device
    }

    /// Bridge with Unmanaged.takeUnretainedValue() inside withExtendedLifetime(self).
    public var unretainedAddress: UInt {
      unsafe UInt(bitPattern: Unmanaged.passUnretained(device as AnyObject).toOpaque())
    }
  }

  /// Strongly owns an IOSurface while registered. The caller retains its own ownership.
  public final class ExternalIOSurfaceHandle: Sendable {
    internal let surface: IOSurface

    /// Accepts an IOSurface from the producer's platform module.
    public init?(retaining object: AnyObject) {
      guard let surface = object as? IOSurface else { return nil }
      self.surface = surface
    }
  }

  /// Keeps a Metal texture alive independently of the producer's reference.
  public final class ExternalMetalTextureHandle: Sendable {
    internal let texture: MetalTextureRef

    /// Accepts a shader-readable two-dimensional Metal texture.
    public init?(retaining object: AnyObject) {
      guard let texture = object as? any MTLTexture, texture.textureType == .type2D,
        texture.usage.isEmpty || texture.usage.contains(.shaderRead),
        let retained = MetalTextureRef(retaining: object)
      else { return nil }
      self.texture = retained
    }
  }

  /// Retains a cross-queue shared event. Never reset or signal a consumer event.
  public final class ExternalMetalEventHandle: Sendable {
    internal let event: any MTLSharedEvent

    /// Accepts a shared event from the producer's platform module.
    public init?(retaining object: AnyObject) {
      guard let event = object as? any MTLSharedEvent else { return nil }
      self.event = event
    }

    /// Bridge with Unmanaged.takeUnretainedValue() inside withExtendedLifetime(self).
    public var unretainedAddress: UInt {
      unsafe UInt(bitPattern: Unmanaged.passUnretained(event as AnyObject).toOpaque())
    }

    /// The most recent value reached by the GPU.
    public var signaledValue: UInt64 { event.signaledValue }
  }
#endif
