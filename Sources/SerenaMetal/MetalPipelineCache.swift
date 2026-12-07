import SerenaRender
import Synchronization

#if canImport(CSerenaMetal)
  internal import CSerenaMetal
#endif

internal struct MetalUberPipelineKey: Hashable, Sendable {
  let variant: MetalUberVariant
  let blendMode: MetalBlendMode
  let pinnedKind: PrimitiveKind?
  let pixelFormat: MetalPixelFormat
}

internal struct MetalLayerBlurKey: Hashable, Sendable {
  let mode: UInt32
  let additive: Bool
}

/// Thread-safe `@safe` cache of compiled `MTLRenderPipelineState` objects specialized via
/// function constants from Serena's unified MSL shader library.
@safe
internal final class MetalPipelineCache: @unchecked Sendable {
  private struct State: Sendable {
    var closed = false
    var uberPipelines: [MetalUberPipelineKey: MetalPipelineHandle] = [:]
    var backdropDownPipeline: MetalPipelineHandle?
    var backdropUpPipeline: MetalPipelineHandle?
    var backdropCompositePipeline: MetalPipelineHandle?
    var layerBlurPipelines: [MetalLayerBlurKey: MetalPipelineHandle] = [:]
    var clearColorPipelines: [MetalPixelFormat: MetalPipelineHandle] = [:]
    var presentBlitPipelines: [MetalPixelFormat: MetalPipelineHandle] = [:]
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
    var blurAdditive = false
  }

  private let device: MetalDeviceHandle
  private let library: MetalLibraryHandle
  private let supportsDualSource: Bool
  private let state = Mutex<State>(State())

  init(
    device: MetalDeviceHandle,
    library: MetalLibraryHandle,
    supportsDualSource: Bool
  ) {
    self.device = device
    self.library = library
    self.supportsDualSource = supportsDualSource
  }

  deinit {
    releaseAll()
  }

  /// Idempotently releases every cached `MTLRenderPipelineState` and marks the cache closed.
  func releaseAll() {
    let drained: [MetalPipelineHandle] = state.withLock { s in
      s.closed = true
      var handles: [MetalPipelineHandle] = []
      handles.append(contentsOf: s.uberPipelines.values)
      s.uberPipelines.removeAll()
      if let p = s.backdropDownPipeline { handles.append(p) }
      s.backdropDownPipeline = nil
      if let p = s.backdropUpPipeline { handles.append(p) }
      s.backdropUpPipeline = nil
      if let p = s.backdropCompositePipeline { handles.append(p) }
      s.backdropCompositePipeline = nil
      handles.append(contentsOf: s.layerBlurPipelines.values)
      s.layerBlurPipelines.removeAll()
      handles.append(contentsOf: s.clearColorPipelines.values)
      s.clearColorPipelines.removeAll()
      handles.append(contentsOf: s.presentBlitPipelines.values)
      s.presentBlitPipelines.removeAll()
      return handles
    }
    for pipe in drained {
      Self.releasePipelineHandle(pipe)
    }
  }

  func uberPipeline(
    variant: MetalUberVariant,
    blendMode: MetalBlendMode,
    pinnedKind: PrimitiveKind? = nil,
    pixelFormat: MetalPixelFormat = .rgba16Float
  ) throws(MetalError) -> MetalPipelineHandle {
    let effectiveVariant: MetalUberVariant =
      (variant == .lcdDualSource && blendMode != .dualSourceLCD) ? .windfoil : variant
    if effectiveVariant == .lcdDualSource && !supportsDualSource {
      throw .pipelineCreationFailed(
        name: "uber.lcdDualSource",
        message: "Dual-source blending is unsupported on this Metal adapter"
      )
    }
    let effectivePinned =
      (effectiveVariant == .windfoil && blendMode == .sourceOver) ? pinnedKind : nil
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
        fragmentFn: isLCD ? "uber_fs_lcd" : "uber_fs",
        pixelFormat: pixelFormat,
        blendMode: blendMode,
        pinnedKind: effectivePinned,
        useOutlineTex: effectiveVariant != .classic,
        outlineSubpixel: isLCD
      )
    )
  }

  func backdropDown() throws(MetalError) -> MetalPipelineHandle {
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

  func backdropUp() throws(MetalError) -> MetalPipelineHandle {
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

  func backdropComposite() throws(MetalError) -> MetalPipelineHandle {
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

  func layerBlur(mode: UInt32 = 0, additive: Bool) throws(MetalError) -> MetalPipelineHandle {
    let key = MetalLayerBlurKey(mode: mode, additive: additive)
    return try cached(
      read: { $0.layerBlurPipelines[key] },
      write: { $0.layerBlurPipelines[key] = $1 },
      spec: PipelineSpec(
        name: "layerBlur.m\(mode).\(additive ? "add" : "norm")",
        vertexFn: "layer_blur_vs",
        fragmentFn: "layer_blur_fs",
        pixelFormat: .rgba16Float,
        blendMode: .none,
        blurMode: mode,
        blurAdditive: additive
      )
    )
  }

  func clearColor(
    pixelFormat: MetalPixelFormat = .rgba16Float
  ) throws(MetalError) -> MetalPipelineHandle {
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

  func presentBlit(format: MetalPixelFormat) throws(MetalError) -> MetalPipelineHandle {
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

  private func cached(
    read: (State) -> MetalPipelineHandle?,
    write: (inout State, MetalPipelineHandle) -> Void,
    spec: PipelineSpec
  ) throws(MetalError) -> MetalPipelineHandle {
    let preflight: Result<MetalPipelineHandle?, MetalError> = state.withLock { s in
      if s.closed { return .failure(.unavailable("MetalPipelineCache has been released")) }
      return .success(read(s))
    }
    if let existing = try preflight.get() {
      return existing
    }
    let created = try createPipeline(spec)
    let outcome: (result: Result<MetalPipelineHandle, MetalError>, discard: MetalPipelineHandle?) =
      state.withLock { s in
        if s.closed {
          return (.failure(.unavailable("MetalPipelineCache has been released")), created)
        }
        if let winner = read(s) {
          return (.success(winner), created)
        }
        write(&s, created)
        return (.success(created), nil)
      }
    if let discard = outcome.discard {
      Self.releasePipelineHandle(discard)
    }
    return try outcome.result.get()
  }

  private static func releasePipelineHandle(_ pipe: MetalPipelineHandle) {
    #if canImport(CSerenaMetal)
      unsafe serena_metal_pipeline_release(pipe.opaque)
    #else
      _ = pipe
    #endif
  }

  private func createPipeline(_ spec: PipelineSpec) throws(MetalError) -> MetalPipelineHandle {
    #if canImport(CSerenaMetal)
      var errBuf = [CChar](repeating: 0, count: MetalErrorBuffer.capacity)
      let handle: MetalPipelineHandle? = spec.vertexFn.withCString { vsPtr in
        spec.fragmentFn.withCString { fsPtr in
          errBuf.withUnsafeMutableBufferPointer { errPtr in
            var desc = unsafe SerenaMetalPipelineDesc(
              vertex_fn: vsPtr,
              fragment_fn: fsPtr,
              pixel_format: spec.pixelFormat.rawValue,
              blend_mode: spec.blendMode.rawValue,
              pinned_kind: spec.pinnedKind?.shaderValue ?? -1.0,
              has_pinned_kind: spec.pinnedKind != nil ? 1 : 0,
              use_outline_tex: spec.useOutlineTex ? 1 : 0,
              outline_subpixel: spec.outlineSubpixel ? 1 : 0,
              blur_mode: spec.blurMode,
              blur_additive: spec.blurAdditive ? 1 : 0
            )
            guard
              let raw = unsafe serena_metal_pipeline_create(
                device.opaque, library.opaque, &desc, errPtr.baseAddress, errPtr.count)
            else {
              return nil
            }
            return unsafe MetalPipelineHandle(raw)
          }
        }
      }
      guard let handle else {
        let msg = MetalErrorBuffer.decode(errBuf, fallback: "Failed to create Metal pipeline")
        throw .pipelineCreationFailed(name: spec.name, message: msg)
      }
      return handle
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }
}
