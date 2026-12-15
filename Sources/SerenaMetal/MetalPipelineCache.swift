import SerenaRender
import Synchronization

#if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
  internal import Metal
#endif

internal struct MetalUberPipelineKey: Hashable, Sendable {
  let variant: ActiveUberVariant
  let blendMode: MetalBlendMode
  let pinnedKind: PrimitiveKind?
  let pixelFormat: MetalPixelFormat
}

/// Thread-safe `@safe` cache of compiled `MTLRenderPipelineState` objects specialized via
/// function constants from Serena's unified MSL shader library.
@safe
internal final class MetalPipelineCache: Sendable {
  internal struct State: Sendable {
    var closed = false
    var uberPipelines: [MetalUberPipelineKey: MetalRenderPipeline] = [:]
    var backdropDownPipeline: MetalRenderPipeline?
    var backdropUpPipeline: MetalRenderPipeline?
    var backdropCompositePipeline: MetalRenderPipeline?
    var layerBlurPipelines: [UInt32: MetalRenderPipeline] = [:]
    var clearColorPipelines: [MetalPixelFormat: MetalRenderPipeline] = [:]
    var presentBlitPipelines: [MetalPixelFormat: MetalRenderPipeline] = [:]
    var effectPipeline: MetalRenderPipeline?
    var customEffectPipelines: [UInt64: MetalRenderPipeline] = [:]
  }

  private struct PipelineSpec {
    let name: String
    let vertexFn: String
    let fragmentFn: String
    let pixelFormat: MetalPixelFormat
    let blendMode: MetalBlendMode
    var pinnedKind: PrimitiveKind?
    var useOutlineTex = false
    var outlineSubpixel = false
    var blurMode: UInt32 = 0

    var archiveKey: String {
      let pin = pinnedKind.map { String($0.rawValue) } ?? "none"
      return "\(vertexFn)|\(fragmentFn)|\(pixelFormat.rawValue)|\(blendMode.rawValue)"
        + "|\(pin)|\(useOutlineTex)|\(outlineSubpixel)|\(blurMode)"
    }
  }

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    internal let device: any MTLDevice
    private let library: any MTLLibrary
  #endif
  private let supportsDualSource: Bool
  private let binaryArchive: MetalBinaryArchiveCache?
  internal let state = Mutex<State>(State())

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    init(
      device: any MTLDevice,
      library: any MTLLibrary,
      supportsDualSource: Bool,
      binaryArchive: MetalBinaryArchiveCache? = nil
    ) {
      self.device = device
      self.library = library
      self.supportsDualSource = supportsDualSource
      self.binaryArchive = binaryArchive
    }
  #else
    init(
      supportsDualSource: Bool,
      binaryArchive: MetalBinaryArchiveCache? = nil
    ) {
      self.supportsDualSource = supportsDualSource
      self.binaryArchive = binaryArchive
    }
  #endif

  deinit {
    releaseAll()
  }

  /// Idempotently releases every cached `MTLRenderPipelineState` and marks the cache closed.
  func releaseAll() {
    let drained: [MetalRenderPipeline] = state.withLock { s in
      s.closed = true
      var pipelines: [MetalRenderPipeline] = []
      pipelines.append(contentsOf: s.uberPipelines.values)
      s.uberPipelines.removeAll()
      if let p = s.backdropDownPipeline { pipelines.append(p) }
      s.backdropDownPipeline = nil
      if let p = s.backdropUpPipeline { pipelines.append(p) }
      s.backdropUpPipeline = nil
      if let p = s.backdropCompositePipeline { pipelines.append(p) }
      s.backdropCompositePipeline = nil
      pipelines.append(contentsOf: s.layerBlurPipelines.values)
      s.layerBlurPipelines.removeAll()
      pipelines.append(contentsOf: s.clearColorPipelines.values)
      s.clearColorPipelines.removeAll()
      pipelines.append(contentsOf: s.presentBlitPipelines.values)
      s.presentBlitPipelines.removeAll()
      if let p = s.effectPipeline { pipelines.append(p) }
      s.effectPipeline = nil
      pipelines.append(contentsOf: s.customEffectPipelines.values)
      s.customEffectPipelines.removeAll()
      return pipelines
    }
    _ = drained
  }

  func uberPipeline(
    variant: ActiveUberVariant,
    blendMode: MetalBlendMode,
    pinnedKind: PrimitiveKind? = nil,
    pixelFormat: MetalPixelFormat = .rgba16Float
  ) throws(SerenaGPUError) -> MetalRenderPipeline {
    let effectiveVariant: ActiveUberVariant =
      (variant == .lcdDualSource && blendMode != .dualSourceLCD) ? .windfoil : variant
    if effectiveVariant == .lcdDualSource && !supportsDualSource {
      throw .shaderCompilationFailed(
        shader: "uber.lcdDualSource",
        message: "Dual-source blending is unsupported on this Metal adapter"
      )
    }
    let effectivePinned =
      (effectiveVariant != .lcdDualSource && blendMode == .sourceOver) ? pinnedKind : nil
    let key = MetalUberPipelineKey(
      variant: effectiveVariant,
      blendMode: blendMode,
      pinnedKind: effectivePinned,
      pixelFormat: pixelFormat
    )
    let isLCD = effectiveVariant == .lcdDualSource
    return try cached(
      read: { $0.uberPipelines[key] },
      write: { $0.uberPipelines[key] = $1 },
      spec: PipelineSpec(
        name: "uber.\(effectiveVariant).\(blendMode)",
        vertexFn: "uber_vs",
        fragmentFn: blendMode == .unitClamp
          ? "uber_fs_unit_clamp" : isLCD ? "uber_fs_lcd" : "uber_fs",
        pixelFormat: pixelFormat,
        blendMode: blendMode,
        pinnedKind: effectivePinned,
        useOutlineTex: effectiveVariant != .classic,
        outlineSubpixel: isLCD
      )
    )
  }

  func backdropDown() throws(SerenaGPUError) -> MetalRenderPipeline {
    try cached(
      read: { $0.backdropDownPipeline },
      write: { $0.backdropDownPipeline = $1 },
      spec: PipelineSpec(
        name: "backdropBlur.down",
        vertexFn: "backdrop_blur_vs",
        fragmentFn: "backdrop_blur_fs_down",
        pixelFormat: .rgba16Float,
        blendMode: .none
      )
    )
  }

  func backdropUp() throws(SerenaGPUError) -> MetalRenderPipeline {
    try cached(
      read: { $0.backdropUpPipeline },
      write: { $0.backdropUpPipeline = $1 },
      spec: PipelineSpec(
        name: "backdropBlur.up",
        vertexFn: "backdrop_blur_vs",
        fragmentFn: "backdrop_blur_fs_up",
        pixelFormat: .rgba16Float,
        blendMode: .none
      )
    )
  }

  func backdropComposite() throws(SerenaGPUError) -> MetalRenderPipeline {
    try cached(
      read: { $0.backdropCompositePipeline },
      write: { $0.backdropCompositePipeline = $1 },
      spec: PipelineSpec(
        name: "backdropComposite",
        vertexFn: "backdrop_composite_vs",
        fragmentFn: "backdrop_composite_fs",
        pixelFormat: .rgba16Float,
        blendMode: .sourceOver
      )
    )
  }

  func layerBlur(mode: UInt32 = 0) throws(SerenaGPUError) -> MetalRenderPipeline {
    return try cached(
      read: { $0.layerBlurPipelines[mode] },
      write: { $0.layerBlurPipelines[mode] = $1 },
      spec: PipelineSpec(
        name: "layerBlur.m\(mode)",
        vertexFn: "layer_blur_vs",
        fragmentFn: "layer_blur_fs",
        pixelFormat: .rgba16Float,
        blendMode: mode == 3 ? .dstOver : .none,
        blurMode: mode
      )
    )
  }

  func clearColor(
    pixelFormat: MetalPixelFormat = .rgba16Float
  ) throws(SerenaGPUError) -> MetalRenderPipeline {
    try cached(
      read: { $0.clearColorPipelines[pixelFormat] },
      write: { $0.clearColorPipelines[pixelFormat] = $1 },
      spec: PipelineSpec(
        name: "clearColor.\(pixelFormat)",
        vertexFn: "clear_color_vs",
        fragmentFn: "clear_color_fs",
        pixelFormat: pixelFormat,
        blendMode: .none
      )
    )
  }

  func presentBlit(format: MetalPixelFormat) throws(SerenaGPUError) -> MetalRenderPipeline {
    try cached(
      read: { $0.presentBlitPipelines[format] },
      write: { $0.presentBlitPipelines[format] = $1 },
      spec: PipelineSpec(
        name: "presentBlit.\(format)",
        vertexFn: "present_blit_vs",
        fragmentFn: "present_blit_fs",
        pixelFormat: format,
        blendMode: .none
      )
    )
  }

  func effectPipeline() throws(SerenaGPUError) -> MetalRenderPipeline {
    try cached(
      read: { $0.effectPipeline },
      write: { $0.effectPipeline = $1 },
      spec: PipelineSpec(
        name: "effect",
        vertexFn: "effect_vs",
        fragmentFn: "effect_fs",
        pixelFormat: .rgba16Float,
        blendMode: .sourceOver
      )
    )
  }

  private func cached(
    read: (State) -> MetalRenderPipeline?,
    write: (inout State, MetalRenderPipeline) -> Void,
    spec: PipelineSpec
  ) throws(SerenaGPUError) -> MetalRenderPipeline {
    let preflight: Result<MetalRenderPipeline?, SerenaGPUError> = state.withLock { s in
      if s.closed {
        return .failure(.hardwareUnavailable("MetalPipelineCache has been released"))
      }
      return .success(read(s))
    }
    if let existing = try preflight.get() {
      return existing
    }
    let created = try createPipeline(spec)
    let outcome:
      (result: Result<MetalRenderPipeline, SerenaGPUError>, discard: MetalRenderPipeline?) =
        state.withLock { s in
          if s.closed {
            return (
              .failure(.hardwareUnavailable("MetalPipelineCache has been released")), created
            )
          }
          if let winner = read(s) {
            return (.success(winner), created)
          }
          write(&s, created)
          return (.success(created), nil)
        }
    _ = outcome.discard
    return try outcome.result.get()
  }

  private func createPipeline(_ spec: PipelineSpec) throws(SerenaGPUError) -> MetalRenderPipeline {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      let constants = MTLFunctionConstantValues()
      Self.setFunctionConstant(
        constants, spec.pinnedKind?.shaderValue ?? -1.0, type: .float, index: 0)
      Self.setFunctionConstant(constants, spec.useOutlineTex, type: .bool, index: 1)
      Self.setFunctionConstant(constants, spec.outlineSubpixel, type: .bool, index: 2)
      Self.setFunctionConstant(constants, spec.blurMode, type: .uint, index: 3)

      let vertexFn: any MTLFunction
      let fragmentFn: any MTLFunction
      do {
        vertexFn = try library.makeFunction(name: spec.vertexFn, constantValues: constants)
        fragmentFn = try library.makeFunction(name: spec.fragmentFn, constantValues: constants)
      } catch {
        throw .shaderCompilationFailed(shader: spec.name, message: String(describing: error))
      }

      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = vertexFn
      descriptor.fragmentFunction = fragmentFn
      guard let attachment = descriptor.colorAttachments[0] else {
        throw .shaderCompilationFailed(
          shader: spec.name, message: "Missing color attachment 0 on MTLRenderPipelineDescriptor")
      }
      attachment.pixelFormat = spec.pixelFormat.mtlPixelFormat
      attachment.writeMask = .all
      Self.configureBlend(on: attachment, mode: spec.blendMode)

      let archiveKey = spec.archiveKey
      if let cachedState = binaryArchive?.tryMakePipelineFromArchive(
        device: device, key: archiveKey, descriptor: descriptor
      ) {
        return MetalRenderPipeline(cachedState)
      }

      descriptor.binaryArchives = nil
      do {
        let pipelineState = try device.makeRenderPipelineState(descriptor: descriptor)
        binaryArchive?.recordMissedPipeline(key: archiveKey, descriptor: descriptor)
        return MetalRenderPipeline(pipelineState)
      } catch {
        throw .shaderCompilationFailed(shader: spec.name, message: String(describing: error))
      }
    #else
      throw .hardwareUnavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }
}

extension MetalPipelineCache {
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    internal static func setFunctionConstant<T: BitwiseCopyable>(
      _ values: MTLFunctionConstantValues,
      _ value: T,
      type: MTLDataType,
      index: Int
    ) {
      var copy = value
      withUnsafeBytes(of: &copy) { raw in
        guard let base = raw.baseAddress else { return }
        unsafe values.setConstantValue(base, type: type, index: index)
      }
    }

    internal static func configureBlend(
      on attachment: MTLRenderPipelineColorAttachmentDescriptor,
      mode: MetalBlendMode
    ) {
      if mode == .none {
        attachment.isBlendingEnabled = false
        return
      }
      attachment.isBlendingEnabled = true
      attachment.rgbBlendOperation = .add
      attachment.alphaBlendOperation = .add
      attachment.sourceRGBBlendFactor = .one
      attachment.sourceAlphaBlendFactor = .one
      switch mode {
      case .additive, .unitClamp:
        if mode == .unitClamp {
          attachment.rgbBlendOperation = .min
          attachment.alphaBlendOperation = .min
        }
        attachment.destinationRGBBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .one
      case .dstOver:
        attachment.sourceRGBBlendFactor = .oneMinusDestinationAlpha
        attachment.sourceAlphaBlendFactor = .oneMinusDestinationAlpha
        attachment.destinationRGBBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .one
      case .dstIn, .dstOut:
        attachment.sourceRGBBlendFactor = .zero
        attachment.sourceAlphaBlendFactor = .zero
        let factor: MTLBlendFactor = mode == .dstIn ? .sourceAlpha : .oneMinusSourceAlpha
        attachment.destinationRGBBlendFactor = factor
        attachment.destinationAlphaBlendFactor = factor
      case .dualSourceLCD:
        attachment.destinationRGBBlendFactor = .oneMinusSource1Color
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
      case .sourceOver, .none:
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
      }
    }
  #endif

  func customEffectPipeline(
    shader: CustomEffectShader, mslFunction: String
  ) throws(SerenaGPUError) -> MetalRenderPipeline {
    let keyHash = shader.pipelineKey
    let preflight: Result<MetalRenderPipeline?, SerenaGPUError> = state.withLock { s in
      if s.closed {
        return .failure(.hardwareUnavailable("MetalPipelineCache has been released"))
      }
      return .success(s.customEffectPipelines[keyHash])
    }
    if let existing = try preflight.get() {
      return existing
    }
    let created = try createCustomEffectPipeline(
      shaderID: shader.id, mslFunction: mslFunction, safeMath: shader.safeMath)
    let outcome:
      (result: Result<MetalRenderPipeline, SerenaGPUError>, discard: MetalRenderPipeline?) =
        state.withLock { s in
          if s.closed {
            return (
              .failure(.hardwareUnavailable("MetalPipelineCache has been released")), created
            )
          }
          if let winner = s.customEffectPipelines[keyHash] {
            return (.success(winner), created)
          }
          s.customEffectPipelines[keyHash] = created
          return (.success(created), nil)
        }
    _ = outcome.discard
    return try outcome.result.get()
  }

  private func createCustomEffectPipeline(
    shaderID: UInt32,
    mslFunction: String, safeMath: Bool
  ) throws(SerenaGPUError) -> MetalRenderPipeline {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      let source = MetalShaders.customEffectMSL(body: mslFunction)
      let customLib = try MetalLibraryCache.shared.library(
        device: device, source: source, shaderName: "customEffect.\(shaderID)", safeMath: safeMath
      )
      guard let vertexFn = customLib.makeFunction(name: "effect_vs"),
        let fragmentFn = customLib.makeFunction(name: "effect_custom_fs")
      else {
        throw .shaderCompilationFailed(
          shader: "customEffect.\(shaderID)",
          message: "Missing effect_vs or effect_custom_fs entry point"
        )
      }
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = vertexFn
      descriptor.fragmentFunction = fragmentFn
      guard let attachment = descriptor.colorAttachments[0] else {
        throw .shaderCompilationFailed(
          shader: "customEffect.\(shaderID)", message: "Missing color attachment 0")
      }
      attachment.pixelFormat = MetalPixelFormat.rgba16Float.mtlPixelFormat
      attachment.writeMask = .all
      Self.configureBlend(on: attachment, mode: .sourceOver)
      do {
        return MetalRenderPipeline(try device.makeRenderPipelineState(descriptor: descriptor))
      } catch {
        throw .shaderCompilationFailed(
          shader: "customEffect.\(shaderID)", message: String(describing: error))
      }
    #else
      throw .hardwareUnavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }
}
