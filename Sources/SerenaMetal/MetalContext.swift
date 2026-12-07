import SerenaRender

#if canImport(CSerenaMetal)
  internal import CSerenaMetal
#endif

internal enum MetalDeviceTag {}
internal enum MetalLibraryTag {}
internal enum MetalPipelineTag {}
internal enum MetalBufferTag {}
internal enum MetalTextureTag {}
internal enum MetalSamplerTag {}
internal enum MetalCmdBufTag {}
internal enum MetalRenderEncTag {}
internal enum MetalDrawableTag {}

/// Zero-cost `@safe` phantom-typed wrapper isolating opaque `CSerenaMetal` pointers.
@safe
internal struct MetalHandle<Tag>: BitwiseCopyable, @unchecked Sendable, Equatable, Hashable {
  #if canImport(CSerenaMetal)
    private let raw: OpaquePointer

    @unsafe
    init(_ raw: OpaquePointer) {
      unsafe self.raw = unsafe raw
    }

    @unsafe
    var opaque: OpaquePointer {
      unsafe raw
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
      unsafe lhs.raw == rhs.raw
    }

    func hash(into hasher: inout Hasher) {
      hasher.combine(UInt(bitPattern: unsafe raw))
    }
  #else
    private let raw: UInt

    init(_ raw: UInt = 0) {
      self.raw = raw
    }
  #endif
}

internal typealias MetalDeviceHandle = MetalHandle<MetalDeviceTag>
internal typealias MetalLibraryHandle = MetalHandle<MetalLibraryTag>
internal typealias MetalPipelineHandle = MetalHandle<MetalPipelineTag>
internal typealias MetalBufferHandle = MetalHandle<MetalBufferTag>
internal typealias MetalTextureHandle = MetalHandle<MetalTextureTag>
internal typealias MetalSamplerHandle = MetalHandle<MetalSamplerTag>
internal typealias MetalCmdBufHandle = MetalHandle<MetalCmdBufTag>
internal typealias MetalRenderEncHandle = MetalHandle<MetalRenderEncTag>
internal typealias MetalDrawableHandle = MetalHandle<MetalDrawableTag>

internal enum MetalErrorBuffer {
  static let capacity = 1_024

  static func decode(_ buffer: [CChar], fallback: String) -> String {
    let utf8 = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    let text = String(decoding: utf8, as: UTF8.self)
    return text.isEmpty ? fallback : text
  }
}

/// `@safe` owner of an Apple Metal device, command queue, unified MSL library, linear sampler,
/// and thread-safe compiled render pipeline cache.
@safe
public final class MetalContext: @unchecked Sendable {
  /// Returns `true` when compiled with `CSerenaMetal` and a hardware Metal device is available.
  public static var isSupported: Bool {
    #if canImport(CSerenaMetal)
      return serena_metal_is_supported() != 0
    #else
      return false
    #endif
  }

  /// Capabilities and identity of the active Metal GPU adapter.
  public let adapterInfo: MetalAdapterInfo

  internal let device: MetalDeviceHandle
  internal let library: MetalLibraryHandle
  internal let linearSampler: MetalSamplerHandle
  internal let pipelines: MetalPipelineCache

  /// Initializes a native Apple Metal device, retrieves or compiles the unified MSL library
  /// (process-cached on `(registryID, sourceHash)`), and prepares the pipeline cache.
  public init() throws(MetalError) {
    #if canImport(CSerenaMetal)
      let (createdDevice, info) = try Self.createDevice()
      var committed = false
      var createdLibrary: MetalLibraryHandle?
      var createdSampler: MetalSamplerHandle?
      defer {
        if !committed {
          if let s = createdSampler { unsafe serena_metal_sampler_release(s.opaque) }
          if let l = createdLibrary { unsafe serena_metal_library_release(l.opaque) }
          unsafe serena_metal_device_release(createdDevice.opaque)
        }
      }

      let lib = try Self.compileLibrary(device: createdDevice)
      createdLibrary = lib

      guard let rawSampler = unsafe serena_metal_sampler_create_linear(createdDevice.opaque) else {
        throw .resourceCreationFailed("Failed to create linear MTLSamplerState")
      }
      let sampler = unsafe MetalSamplerHandle(rawSampler)
      createdSampler = sampler

      self.adapterInfo = info
      self.device = createdDevice
      self.library = lib
      self.linearSampler = sampler
      self.pipelines = MetalPipelineCache(
        device: createdDevice,
        library: lib,
        supportsDualSource: info.supportsDualSourceBlending
      )
      committed = true
    #else
      throw .unavailable("SerenaMetal is unavailable in this build configuration")
    #endif
  }

  deinit {
    pipelines.releaseAll()
    #if canImport(CSerenaMetal)
      unsafe serena_metal_sampler_release(linearSampler.opaque)
      unsafe serena_metal_library_release(library.opaque)
      unsafe serena_metal_device_release(device.opaque)
    #endif
  }

  /// Compiles and caches every Metal render pipeline specialization on the active GPU, returning
  /// the validated pipeline names.
  public func validateAllShaders() throws(MetalError) -> [String] {
    var validated: [String] = []
    validated.reserveCapacity(18)

    _ = try pipelines.uberPipeline(variant: .classic, blendMode: .sourceOver)
    validated.append("uber.classic.sourceOver")

    _ = try pipelines.uberPipeline(variant: .windfoil, blendMode: .sourceOver)
    validated.append("uber.windfoil.sourceOver")

    _ = try pipelines.uberPipeline(variant: .windfoil, blendMode: .additive)
    validated.append("uber.windfoil.additive")

    if adapterInfo.supportsDualSourceBlending {
      _ = try pipelines.uberPipeline(variant: .lcdDualSource, blendMode: .dualSourceLCD)
      validated.append("uber.lcdDualSource")
    }

    for kind in [PrimitiveKind.rect, .shadow, .glyph] {
      _ = try pipelines.uberPipeline(variant: .windfoil, blendMode: .sourceOver, pinnedKind: kind)
      validated.append("uber.pinned.\(kind)")
    }

    _ = try pipelines.backdropDown()
    validated.append("backdropBlur.down")
    _ = try pipelines.backdropUp()
    validated.append("backdropBlur.up")
    _ = try pipelines.backdropComposite()
    validated.append("backdropComposite")

    _ = try pipelines.layerBlur(mode: 0, additive: false)
    validated.append("layerBlur.normal")
    _ = try pipelines.layerBlur(mode: 0, additive: true)
    validated.append("layerBlur.additive")
    _ = try pipelines.layerBlur(mode: 2, additive: false)
    validated.append("layerBlur.areaPrefilter")
    _ = try pipelines.layerBlur(mode: 3, additive: false)
    validated.append("layerBlur.downsample")

    _ = try pipelines.clearColor()
    validated.append("clearColor")

    for format in [MetalPixelFormat.rgba8Unorm, .bgra8Unorm, .bgra8UnormSRGB] {
      _ = try pipelines.presentBlit(format: format)
      validated.append("presentBlit.\(format)")
    }
    return validated
  }

  #if canImport(CSerenaMetal)
    private static func createDevice() throws(MetalError) -> (MetalDeviceHandle, MetalAdapterInfo) {
      var errBuf = [CChar](repeating: 0, count: MetalErrorBuffer.capacity)
      var rawInfo = SerenaMetalDeviceInfo()
      let created: MetalDeviceHandle? = errBuf.withUnsafeMutableBufferPointer { errPtr in
        guard
          let raw = unsafe serena_metal_device_create(&rawInfo, errPtr.baseAddress, errPtr.count)
        else {
          return nil
        }
        return unsafe MetalDeviceHandle(raw)
      }
      guard let created else {
        let msg = MetalErrorBuffer.decode(errBuf, fallback: "Failed to create Metal device")
        throw .unavailable(msg)
      }
      let info = MetalAdapterInfo(
        name: Self.decodeDeviceName(rawInfo),
        hasUnifiedMemory: rawInfo.has_unified_memory != 0,
        maxTextureDimension2D: Int(rawInfo.max_tex_2d),
        supportsDualSourceBlending: rawInfo.supports_dual_src != 0,
        supportsTimestampQueries: rawInfo.supports_timestamps != 0,
        registryID: rawInfo.registry_id
      )
      return (created, info)
    }

    private static func compileLibrary(
      device: MetalDeviceHandle
    ) throws(MetalError) -> MetalLibraryHandle {
      var errBuf = [CChar](repeating: 0, count: MetalErrorBuffer.capacity)
      let lib: MetalLibraryHandle? = MetalShaders.unifiedMSLSource.withCString { mslPtr in
        errBuf.withUnsafeMutableBufferPointer { errPtr in
          guard
            let raw = unsafe serena_metal_library_create(
              device.opaque, mslPtr, errPtr.baseAddress, errPtr.count)
          else {
            return nil
          }
          return unsafe MetalLibraryHandle(raw)
        }
      }
      guard let lib else {
        let msg = MetalErrorBuffer.decode(errBuf, fallback: "Failed to compile unified MSL library")
        throw .shaderCompilationFailed(shader: "unifiedMSL", message: msg)
      }
      return lib
    }

    private static func decodeDeviceName(_ info: SerenaMetalDeviceInfo) -> String {
      withUnsafeBytes(of: info.name) { raw in
        var bytes: [UInt8] = []
        bytes.reserveCapacity(128)
        for idx in 0..<raw.count {
          let byte = unsafe raw[idx]
          if byte == 0 { break }
          bytes.append(byte)
        }
        return String(decoding: bytes, as: UTF8.self)
      }
    }
  #endif
}
