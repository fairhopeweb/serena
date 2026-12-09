internal import CWebGPU
import SerenaRender

internal enum WebGPUBlendMode: UInt8, Hashable, Sendable {
  case sourceOver = 0
  case additive = 1
  case dualSourceLCD = 2
  case none = 3
  case dstIn = 4
}

internal struct UberPipelineKey: Hashable, Sendable {
  let variant: ActiveUberVariant
  let blendMode: WebGPUBlendMode
  let pinnedKind: PrimitiveKind?
  let formatRaw: UInt32
}

/// `@safe` cache of WebGPU bind group layouts, pipeline layouts, shader modules, samplers, and
/// render pipelines for all Serena shader variants and post-processing passes.
@safe
internal final class WebGPUPipelineCache {
  let context: WebGPUContext
  let linearSampler: SamplerHandle

  // Bind group layouts
  let uberClassicBGL: BindGroupLayoutHandle
  let uberWindfoilBGL: BindGroupLayoutHandle
  let backdropBlurBGL: BindGroupLayoutHandle
  let backdropCompositeGroup1BGL: BindGroupLayoutHandle
  let layerBlurBGL: BindGroupLayoutHandle
  let presentBlitBGL: BindGroupLayoutHandle
  let clearColorBGL: BindGroupLayoutHandle

  // Pipeline layouts
  let uberClassicLayout: PipelineLayoutHandle
  let uberWindfoilLayout: PipelineLayoutHandle
  let backdropBlurLayout: PipelineLayoutHandle
  let backdropCompositeLayout: PipelineLayoutHandle
  let layerBlurLayout: PipelineLayoutHandle
  let presentBlitLayout: PipelineLayoutHandle
  let clearColorLayout: PipelineLayoutHandle

  // Cached modules and pipelines
  private var shaderModules: [String: ShaderModuleHandle] = [:]
  private var uberPipelines: [UberPipelineKey: RenderPipelineHandle] = [:]
  private var backdropDownPipeline: RenderPipelineHandle?
  private var backdropUpPipeline: RenderPipelineHandle?
  private var backdropCompositePipeline: RenderPipelineHandle?
  private var layerBlurPipelines: [Bool: RenderPipelineHandle] = [:]
  private var presentBlitPipelines: [UInt32: RenderPipelineHandle] = [:]
  private var clearColorPipeline: RenderPipelineHandle?

  init(context: WebGPUContext) throws(SerenaGPUError) {
    var sampler: SamplerHandle?
    var bgls: [BindGroupLayoutHandle] = []
    var pls: [PipelineLayoutHandle] = []
    var committed = false
    defer {
      if !committed {
        let procs = context.procs
        withExtendedLifetime(context.libraryBox) {
          for pl in pls.reversed() { unsafe procs.pipelineLayoutRelease(pl.opaque) }
          for bgl in bgls.reversed() { unsafe procs.bindGroupLayoutRelease(bgl.opaque) }
          if let s = sampler { unsafe procs.samplerRelease(s.opaque) }
        }
      }
    }

    let createdSampler = try Self.createLinearSampler(context: context)
    sampler = createdSampler

    let classicBGL = try Self.createUberBGL(context: context, includeOutlines: false)
    bgls.append(classicBGL)
    let windfoilBGL = try Self.createUberBGL(context: context, includeOutlines: true)
    bgls.append(windfoilBGL)
    let blurBGL = try Self.createBackdropBlurBGL(context: context)
    bgls.append(blurBGL)
    let compBGL = try Self.createBackdropCompositeBGL(context: context)
    bgls.append(compBGL)
    let layerBGL = try Self.createLayerBlurBGL(context: context)
    bgls.append(layerBGL)
    let presentBGL = try Self.createPresentBlitBGL(context: context)
    bgls.append(presentBGL)
    let clearBGL = try Self.createClearColorBGL(context: context)
    bgls.append(clearBGL)

    let classicPL = try Self.createPipelineLayout(
      context: context, label: "serena.pl.uber.classic", layouts: [classicBGL])
    pls.append(classicPL)
    let windfoilPL = try Self.createPipelineLayout(
      context: context, label: "serena.pl.uber.windfoil", layouts: [windfoilBGL])
    pls.append(windfoilPL)
    let blurPL = try Self.createPipelineLayout(
      context: context, label: "serena.pl.backdrop.blur", layouts: [blurBGL])
    pls.append(blurPL)
    let compPL = try Self.createPipelineLayout(
      context: context, label: "serena.pl.backdrop.composite", layouts: [classicBGL, compBGL])
    pls.append(compPL)
    let layerPL = try Self.createPipelineLayout(
      context: context, label: "serena.pl.layer.blur", layouts: [layerBGL])
    pls.append(layerPL)
    let presentPL = try Self.createPipelineLayout(
      context: context, label: "serena.pl.present.blit", layouts: [presentBGL])
    pls.append(presentPL)
    let clearPL = try Self.createPipelineLayout(
      context: context, label: "serena.pl.clear.color", layouts: [clearBGL])
    pls.append(clearPL)

    self.context = context
    self.linearSampler = createdSampler
    self.uberClassicBGL = classicBGL
    self.uberWindfoilBGL = windfoilBGL
    self.backdropBlurBGL = blurBGL
    self.backdropCompositeGroup1BGL = compBGL
    self.layerBlurBGL = layerBGL
    self.presentBlitBGL = presentBGL
    self.clearColorBGL = clearBGL
    self.uberClassicLayout = classicPL
    self.uberWindfoilLayout = windfoilPL
    self.backdropBlurLayout = blurPL
    self.backdropCompositeLayout = compPL
    self.layerBlurLayout = layerPL
    self.presentBlitLayout = presentPL
    self.clearColorLayout = clearPL
    committed = true
  }

  deinit {
    let procs = context.procs
    withExtendedLifetime(context.libraryBox) {
      for pipeline in uberPipelines.values {
        unsafe procs.renderPipelineRelease(pipeline.opaque)
      }
      if let p = backdropDownPipeline { unsafe procs.renderPipelineRelease(p.opaque) }
      if let p = backdropUpPipeline { unsafe procs.renderPipelineRelease(p.opaque) }
      if let p = backdropCompositePipeline { unsafe procs.renderPipelineRelease(p.opaque) }
      for pipeline in layerBlurPipelines.values {
        unsafe procs.renderPipelineRelease(pipeline.opaque)
      }
      for pipeline in presentBlitPipelines.values {
        unsafe procs.renderPipelineRelease(pipeline.opaque)
      }
      if let p = clearColorPipeline { unsafe procs.renderPipelineRelease(p.opaque) }
      for mod in shaderModules.values {
        unsafe procs.shaderModuleRelease(mod.opaque)
      }
      unsafe procs.pipelineLayoutRelease(clearColorLayout.opaque)
      unsafe procs.pipelineLayoutRelease(presentBlitLayout.opaque)
      unsafe procs.pipelineLayoutRelease(layerBlurLayout.opaque)
      unsafe procs.pipelineLayoutRelease(backdropCompositeLayout.opaque)
      unsafe procs.pipelineLayoutRelease(backdropBlurLayout.opaque)
      unsafe procs.pipelineLayoutRelease(uberWindfoilLayout.opaque)
      unsafe procs.pipelineLayoutRelease(uberClassicLayout.opaque)
      unsafe procs.bindGroupLayoutRelease(clearColorBGL.opaque)
      unsafe procs.bindGroupLayoutRelease(presentBlitBGL.opaque)
      unsafe procs.bindGroupLayoutRelease(layerBlurBGL.opaque)
      unsafe procs.bindGroupLayoutRelease(backdropCompositeGroup1BGL.opaque)
      unsafe procs.bindGroupLayoutRelease(backdropBlurBGL.opaque)
      unsafe procs.bindGroupLayoutRelease(uberWindfoilBGL.opaque)
      unsafe procs.bindGroupLayoutRelease(uberClassicBGL.opaque)
      unsafe procs.samplerRelease(linearSampler.opaque)
    }
  }
}

extension WebGPUPipelineCache {
  /// Compiles every WGSL shader variant through real Naga inside validation error scopes.
  func validateAllWGSLShaders() throws(SerenaGPUError) -> [String] {
    var shaders: [(String, String)] = [
      ("classic", ShaderComposer.classicWGSL()),
      ("windfoil", ShaderComposer.windfoilWGSL()),
      ("backdropBlur", ShadersWGSL.backdropBlurWGSL),
      ("backdropComposite", ShaderComposer.backdropCompositeWGSL()),
      ("layerBlur", ShadersWGSL.layerBlurWGSL),
      ("windfoilSprings", ShaderComposer.withSpringsWGSL(ShaderComposer.windfoilWGSL())),
      ("blit", ShadersWGSL.blitWGSL),
      ("presentBlit", ShadersWGSL.presentBlitWGSL),
      ("clear", ShadersWGSL.clearWGSL),
      ("clearColor", ShadersWGSL.clearColorWGSL),
    ]
    for kind in ShaderComposer.pinnedKinds {
      if let pinned = ShaderComposer.pinnedKindWGSL(for: kind) {
        shaders.append(("pinned.\(kind)", pinned))
      }
    }
    if context.supportsDualSourceBlending {
      shaders.append(("lcdDualSource", ShaderComposer.lcdDualSourceWGSL()))
    }
    var validated: [String] = []
    validated.reserveCapacity(shaders.count)
    for (name, code) in shaders {
      _ = try shaderModule(key: name, wgsl: code)
      validated.append(name)
    }
    return validated
  }

  func compileVariantShader(_ variant: ActiveUberVariant) throws(SerenaGPUError) {
    switch variant {
    case .classic:
      _ = try shaderModule(key: "classic", wgsl: ShaderComposer.classicWGSL())
    case .windfoil:
      _ = try shaderModule(key: "windfoil", wgsl: ShaderComposer.windfoilWGSL())
    case .lcdDualSource:
      guard context.supportsDualSourceBlending else {
        throw .shaderCompilationFailed(
          shader: "lcdDualSource", message: "Dual-source blending unsupported on adapter")
      }
      _ = try shaderModule(key: "lcdDualSource", wgsl: ShaderComposer.lcdDualSourceWGSL())
    }
  }

  func uberPipeline(
    variant: ActiveUberVariant,
    blendMode: WebGPUBlendMode,
    pinnedKind: PrimitiveKind?,
    targetFormat: WGPUTextureFormat = WGPUTextureFormat_RGBA16Float
  ) throws(SerenaGPUError) -> RenderPipelineHandle {
    let effectiveVariant: ActiveUberVariant =
      (variant == .lcdDualSource && blendMode != .dualSourceLCD) ? .windfoil : variant
    let effectivePinned =
      (effectiveVariant == .windfoil && blendMode == .sourceOver) ? pinnedKind : nil
    let key = UberPipelineKey(
      variant: effectiveVariant,
      blendMode: blendMode,
      pinnedKind: effectivePinned,
      formatRaw: UInt32(truncatingIfNeeded: targetFormat.rawValue)
    )
    if let existing = uberPipelines[key] {
      return existing
    }
    let module = try uberShaderModule(variant: effectiveVariant, pinnedKind: effectivePinned)
    let layout = effectiveVariant == .classic ? uberClassicLayout : uberWindfoilLayout
    let pipeline = try unsafe buildInstancedPipeline(
      label: "serena.pipe.uber.\(effectiveVariant).\(blendMode)",
      layout: layout,
      module: module,
      vertexEntry: "vs",
      fragmentEntry: "fs",
      attributes: unsafe Self.uberInstanceAttributes(),
      targetFormat: targetFormat,
      blendMode: blendMode
    )
    uberPipelines[key] = pipeline
    return pipeline
  }

  func backdropDown() throws(SerenaGPUError) -> RenderPipelineHandle {
    if let existing = backdropDownPipeline { return existing }
    let mod = try shaderModule(key: "backdropBlur", wgsl: ShadersWGSL.backdropBlurWGSL)
    let pipe = try buildFullscreenPipeline(
      label: "serena.pipe.backdrop.down",
      layout: backdropBlurLayout,
      module: mod,
      fragmentEntry: "fs_down",
      constants: [],
      targetFormat: WGPUTextureFormat_RGBA16Float,
      blendMode: .none
    )
    backdropDownPipeline = pipe
    return pipe
  }

  func backdropUp() throws(SerenaGPUError) -> RenderPipelineHandle {
    if let existing = backdropUpPipeline { return existing }
    let mod = try shaderModule(key: "backdropBlur", wgsl: ShadersWGSL.backdropBlurWGSL)
    let pipe = try buildFullscreenPipeline(
      label: "serena.pipe.backdrop.up",
      layout: backdropBlurLayout,
      module: mod,
      fragmentEntry: "fs_up",
      constants: [],
      targetFormat: WGPUTextureFormat_RGBA16Float,
      blendMode: .none
    )
    backdropUpPipeline = pipe
    return pipe
  }

  func backdropComposite() throws(SerenaGPUError) -> RenderPipelineHandle {
    if let existing = backdropCompositePipeline { return existing }
    let mod = try shaderModule(
      key: "backdropComposite", wgsl: ShaderComposer.backdropCompositeWGSL())
    let pipe = try unsafe buildInstancedPipeline(
      label: "serena.pipe.backdrop.composite",
      layout: backdropCompositeLayout,
      module: mod,
      vertexEntry: "vs",
      fragmentEntry: "fs",
      attributes: unsafe Self.backdropInstanceAttributes(),
      targetFormat: WGPUTextureFormat_RGBA16Float,
      blendMode: .sourceOver
    )
    backdropCompositePipeline = pipe
    return pipe
  }

  func layerBlur(additive: Bool) throws(SerenaGPUError) -> RenderPipelineHandle {
    if let existing = layerBlurPipelines[additive] { return existing }
    let mod = try shaderModule(key: "layerBlur", wgsl: ShadersWGSL.layerBlurWGSL)
    let pipe = try buildFullscreenPipeline(
      label: additive ? "serena.pipe.layerBlur.add" : "serena.pipe.layerBlur",
      layout: layerBlurLayout,
      module: mod,
      fragmentEntry: "fs",
      constants: [("MODE", 0.0), ("ADDITIVE", additive ? 1.0 : 0.0)],
      targetFormat: WGPUTextureFormat_RGBA16Float,
      blendMode: .none
    )
    layerBlurPipelines[additive] = pipe
    return pipe
  }

  func presentBlit(format: WGPUTextureFormat) throws(SerenaGPUError) -> RenderPipelineHandle {
    let formatKey = UInt32(truncatingIfNeeded: format.rawValue)
    if let existing = presentBlitPipelines[formatKey] { return existing }
    let mod = try shaderModule(key: "presentBlit", wgsl: ShadersWGSL.presentBlitWGSL)
    let pipe = try buildFullscreenPipeline(
      label: "serena.pipe.present.blit.\(formatKey)",
      layout: presentBlitLayout,
      module: mod,
      fragmentEntry: "fs",
      constants: [],
      targetFormat: format,
      blendMode: .none
    )
    presentBlitPipelines[formatKey] = pipe
    return pipe
  }

  func clearColor() throws(SerenaGPUError) -> RenderPipelineHandle {
    if let existing = clearColorPipeline { return existing }
    let mod = try shaderModule(key: "clearColor", wgsl: ShadersWGSL.clearColorWGSL)
    let pipe = try buildFullscreenPipeline(
      label: "serena.pipe.clear.color",
      layout: clearColorLayout,
      module: mod,
      fragmentEntry: "fs",
      constants: [],
      targetFormat: WGPUTextureFormat_RGBA16Float,
      blendMode: .none
    )
    clearColorPipeline = pipe
    return pipe
  }

  func shaderModule(key: String, wgsl: String) throws(SerenaGPUError) -> ShaderModuleHandle {
    if let cached = shaderModules[key] { return cached }
    let created = try context.createShaderModule(label: "serena.shader.\(key)", wgsl: wgsl)
    shaderModules[key] = created
    return created
  }

  private func uberShaderModule(
    variant: ActiveUberVariant,
    pinnedKind: PrimitiveKind?
  ) throws(SerenaGPUError) -> ShaderModuleHandle {
    if variant == .windfoil, let kind = pinnedKind,
      let code = ShaderComposer.pinnedKindWGSL(for: kind)
    {
      return try shaderModule(key: "pinned.\(kind)", wgsl: code)
    }
    switch variant {
    case .classic:
      return try shaderModule(key: "classic", wgsl: ShaderComposer.classicWGSL())
    case .windfoil:
      return try shaderModule(key: "windfoil", wgsl: ShaderComposer.windfoilWGSL())
    case .lcdDualSource:
      return try shaderModule(key: "lcdDualSource", wgsl: ShaderComposer.lcdDualSourceWGSL())
    }
  }
}
