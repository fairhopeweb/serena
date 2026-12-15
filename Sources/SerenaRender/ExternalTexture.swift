package import SerenaCore
private import Synchronization

/// Registration and upload validation failures.
public enum ExternalTextureError: Error, Sendable {
  case invalidDimensions
  case incompatibleTexture
  case deviceUnavailable
  case invalidUpload
}

/// Stable, process-local reference. Unregistering an ID permanently makes it transparent.
@frozen
public struct ExternalTextureID: BitwiseCopyable, Sendable, Hashable {
  package let rawValue: UInt64
}

/// The storage layout and interpretation of one or more equal-sized producer slots.
@frozen
public struct ExternalTextureDescriptor: BitwiseCopyable, Sendable, Equatable {
  /// A format with the SRGB suffix applies hardware decoding when sampled.
  public enum PixelFormat: UInt8, BitwiseCopyable, Sendable {
    case bgra8Unorm, bgra8UnormSRGB, rgba8Unorm, rgba8UnormSRGB, rgba16Float

    package var hardwareSRGB: Bool { self == .bgra8UnormSRGB || self == .rgba8UnormSRGB }
    package var bytesPerPixel: Int { self == .rgba16Float ? 8 : 4 }
  }

  /// Premultiplication is applied in the declared color space.
  public enum AlphaMode: UInt8, BitwiseCopyable, Sendable {
    case premultiplied, straight
  }

  /// Describes RGB components in storage. Alpha is always linear.
  public enum ColorSpace: UInt8, BitwiseCopyable, Sendable {
    case srgb, linear
  }

  public let width: Int
  public let height: Int
  public let pixelFormat: PixelFormat
  public let alphaMode: AlphaMode
  public let colorSpace: ColorSpace

  public init(
    width: Int, height: Int, pixelFormat: PixelFormat,
    alphaMode: AlphaMode = .premultiplied, colorSpace: ColorSpace = .srgb
  ) {
    self.width = width
    self.height = height
    self.pixelFormat = pixelFormat
    self.alphaMode = alphaMode
    self.colorSpace = colorSpace
  }

  package func validate(maxDimension: Int = 32_768) throws(ExternalTextureError) {
    guard width > 0, height > 0, width <= maxDimension, height <= maxDimension,
      height <= Int.max / width / pixelFormat.bytesPerPixel
    else { throw .invalidDimensions }
  }

  /// Flags shared by Metal, WebGPU and SerenaRef. The low nibble is shared with image quads.
  package var imageFlags: UInt32 {
    var flags: UInt32 = alphaMode == .premultiplied ? 1 : 0
    if colorSpace == .srgb { flags |= 16 }
    if pixelFormat.hardwareSRGB { flags |= 32 }
    return flags | 64
  }
}

/// Provides tightly packed RGBA bytes with the registered dimensions, alpha mode and color space.
/// Called on demand by software rendering or when a platform texture cannot be sampled.
public typealias ExternalTextureFallback = @Sendable () -> RGBA8Framebuffer?

/// A registration retains a producer resource until explicitly closed by the owning app.
package protocol ExternalTextureResource: AnyObject, Sendable {
  func retire()
}

package final class ExternalTexture: Sendable {
  package let descriptor: ExternalTextureDescriptor
  package let resource: (any ExternalTextureResource)?
  package let wake = LiveWakeObservers(nil)
  private let fallback: ExternalTextureFallback?
  private let publication = Atomic<UInt64>(0)

  package var revision: UInt64 { publication.load(ordering: .acquiring) }

  /// Advance under the producer's publication lock, before another renderer can read a new slot.
  package func advanceRevision() {
    _ = publication.wrappingAdd(1, ordering: .releasing)
  }

  fileprivate init(
    descriptor: ExternalTextureDescriptor, resource: (any ExternalTextureResource)?,
    fallback: ExternalTextureFallback?
  ) {
    self.descriptor = descriptor
    self.resource = resource
    self.fallback = fallback
  }

  package func fallbackFrame() -> RGBA8Framebuffer? {
    guard let frame = fallback?(), frame.width == descriptor.width,
      frame.height == descriptor.height, frame.bytes.count == frame.width * frame.height * 4
    else { return nil }
    return frame
  }
}

/// Registry shared by all windows. Publish from any thread. A published texture can appear in
/// multiple views and windows. Unregister after removing all consumers or replacing the producer.
public final class ExternalTextureRegistry: Sendable {
  public static let shared = ExternalTextureRegistry()

  private struct State: Sendable {
    var lastID: UInt64 = 0
    var entries: [ExternalTextureID: ExternalTexture] = [:]
  }

  private let state = Mutex(State())
  private init() {}

  /// Registers a CPU-backed producer. Call publish(id:) after making a new frame available.
  public func register(
    descriptor: ExternalTextureDescriptor, fallback: @escaping ExternalTextureFallback
  ) throws(ExternalTextureError) -> ExternalTextureID {
    try descriptor.validate()
    return insert(descriptor: descriptor, resource: nil, fallback: fallback)
  }

  package func insert(
    descriptor: ExternalTextureDescriptor, resource: (any ExternalTextureResource)?,
    fallback: ExternalTextureFallback?
  ) -> ExternalTextureID {
    let entry = ExternalTexture(descriptor: descriptor, resource: resource, fallback: fallback)
    return state.withLock { state in
      state.lastID += 1
      let id = ExternalTextureID(rawValue: state.lastID)
      state.entries[id] = entry
      return id
    }
  }

  package func texture(_ id: ExternalTextureID) -> ExternalTexture? {
    state.withLock { $0.entries[id] }
  }

  /// Looks up the immutable descriptor for a live registration.
  public func descriptor(for id: ExternalTextureID) -> ExternalTextureDescriptor? {
    texture(id)?.descriptor
  }

  /// Wakes only renderers displaying this stream. Use the fenced overload for Metal producers.
  public func publish(id: ExternalTextureID) {
    guard let entry = texture(id) else { return }
    entry.advanceRevision()
    entry.wake.notify()
  }

  /// Stops future sampling. Outstanding GPU reads keep their resources until completion.
  public func unregister(id: ExternalTextureID) {
    let entry = state.withLock { $0.entries.removeValue(forKey: id) }
    entry?.resource?.retire()
    entry?.wake.notify()
  }
}

extension GPUInstance {
  /// The negative page discriminates external images from atlas draws. Store the ID as four
  /// exactly representable integers in the unused border of a non-repeating image.
  package mutating func bindExternalTexture(_ id: ExternalTextureID, flags: UInt32) {
    params.x = -2
    params.z = Float(flags | (params.z == 4 ? 4 : 0))
    border = id.encoded
  }

  package var externalTextureID: ExternalTextureID? {
    guard params.x == -2, params.y == PrimitiveKind.image.shaderValue,
      params.z >= 64, params.w == 0
    else { return nil }
    return ExternalTextureID(encoded: border)
  }
}

extension ExternalTextureID {
  var encoded: SIMD4<Float> {
    let bits = rawValue
    return SIMD4(
      Float(bits & 0xffff), Float((bits >> 16) & 0xffff),
      Float((bits >> 32) & 0xffff), Float(bits >> 48))
  }

  init?(encoded border: SIMD4<Float>) {
    guard let lo = UInt16(exactly: border.x), let mid = UInt16(exactly: border.y),
      let hi = UInt16(exactly: border.z), let top = UInt16(exactly: border.w)
    else { return nil }
    let bits = UInt64(lo) | (UInt64(mid) << 16) | (UInt64(hi) << 32) | (UInt64(top) << 48)
    guard bits != 0 else { return nil }
    self.init(rawValue: bits)
  }
}
