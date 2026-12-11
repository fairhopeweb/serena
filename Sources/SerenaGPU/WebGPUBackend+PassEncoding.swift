internal import SerenaCore
package import SerenaRef
package import SerenaRender

extension SerenaGPUBackend {
  /// Toggles CoreAnimation transaction-synchronized presentation (`presentsWithTransaction`)
  /// on the underlying hardware renderer during macOS live resize.
  package func setPresentsWithTransaction(_ enabled: Bool) {
    presentsWithTransaction = enabled
    hardwareRenderer?.controls.setPresentsWithTransaction(enabled)
  }

  /// Toggles transaction-synchronized presentation on both the renderer and an attached surface.
  package func setPresentsWithTransaction(
    _ enabled: Bool,
    on surface: borrowing GPUSurfaceTarget
  ) {
    presentsWithTransaction = enabled
    hardwareRenderer?.controls.setPresentsWithTransaction(enabled, on: surface.handle)
  }

  /// Number of currently registered RGBA8 image atlas pages.
  package var imageCount: Int { referenceBackend.imageCount }

  /// Replaces the RGBA8 image atlas page at `index` in-place (overwriting the GPU texture without
  /// reallocating when dimensions match) and invalidates retained partial-damage state.
  package func replaceImage(at index: Int, _ image: RGBA8Framebuffer) {
    guard index >= 0 && index < referenceBackend.imageCount else {
      return
    }
    damagePlanner.invalidate()
    if let renderer = hardwareRenderer?.controls {
      renderer.invalidateRetainedState()
      do {
        try renderer.replaceImage(at: index, image)
      } catch {
        renderer.setDummyImage(at: index)
      }
    }
    referenceBackend.replaceImage(at: index, image)
  }

  /// Truncates registered RGBA8 image atlas pages to at most `count` pages and invalidates retained
  /// partial-damage state when pages are removed.
  package func truncateImages(to count: Int) {
    let clamped = max(count, 0)
    guard clamped < referenceBackend.imageCount else {
      return
    }
    damagePlanner.invalidate()
    if let renderer = hardwareRenderer?.controls {
      renderer.invalidateRetainedState()
      renderer.truncateImages(to: clamped)
    }
    referenceBackend.truncateImages(to: clamped)
  }

  /// Number of currently registered R8 glyph atlas pages.
  package var glyphPageCount: Int { referenceBackend.glyphPageCount }

  /// Replaces the R8 glyph atlas page at `index` in-place (overwriting the GPU texture without
  /// reallocating when dimensions match) and invalidates retained partial-damage state.
  package func replaceGlyphPage(at index: Int, _ page: GlyphPage) {
    guard index >= 0 && index < referenceBackend.glyphPageCount else {
      return
    }
    damagePlanner.invalidate()
    if let renderer = hardwareRenderer?.controls {
      renderer.invalidateRetainedState()
      do {
        try renderer.replaceGlyphPage(at: index, page)
      } catch {
        renderer.setDummyGlyphPage(at: index)
      }
    }
    referenceBackend.replaceGlyphPage(at: index, page)
  }

  /// Truncates registered R8 glyph atlas pages to at most `count` pages and invalidates retained
  /// partial-damage state when pages are removed.
  package func truncateGlyphPages(to count: Int) {
    let clamped = max(count, 0)
    guard clamped < referenceBackend.glyphPageCount else {
      return
    }
    damagePlanner.invalidate()
    if let renderer = hardwareRenderer?.controls {
      renderer.invalidateRetainedState()
      renderer.truncateGlyphPages(to: clamped)
    }
    referenceBackend.truncateGlyphPages(to: clamped)
  }

  /// Compares this backend's current `framebuffer` against a `SerenaRefBackend` oracle.
  package func verifyParity(
    against reference: inout SerenaRefBackend,
    channelTolerance: UInt8 = 0
  ) -> PixelDiff {
    PixelDiff.compare(framebuffer, reference.framebuffer, channelTolerance: channelTolerance)
  }

  /// Submits the exact same frame to both `self` and `reference`, returning their `PixelDiff`.
  package func submitAndVerifyParity(
    against reference: inout SerenaRefBackend,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload] = [],
    channelTolerance: UInt8 = 0
  ) throws(SerenaGPUError) -> PixelDiff {
    try submit(globals: globals, instances: instances, effectPayloads: effectPayloads)
    reference.submit(globals: globals, instances: instances, effectPayloads: effectPayloads)
    return PixelDiff.compare(framebuffer, reference.framebuffer, channelTolerance: channelTolerance)
  }

  /// Renders and presents one frame directly onto `surface` without CPU readback.
  package func present(
    to surface: borrowing GPUSurfaceTarget,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload] = []
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    lastSubmitTimings = .zero
    switch hardwareRenderer {
    case .webGPU(let renderer):
      return try presentToSurface(
        surface.handle, renderer: renderer, globals: globals, instances: instances,
        effectPayloads: effectPayloads)
    #if SerenaMetal && (os(macOS) || os(iOS)) && canImport(SerenaMetal)
      case .metal(let renderer):
        return try presentToSurface(
          surface.handle, renderer: renderer, globals: globals, instances: instances,
          effectPayloads: effectPayloads)
    #endif
    case nil:
      throw .hardwareUnavailable("Real GPU device is required for surface presentation")
    }
  }

  private func presentToSurface(
    _ handle: any GPUSurfaceHandle,
    renderer: some GPUHardwareRenderer,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload]
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    guard renderer.acceptsSurface(handle) else {
      throw .surfaceError("GPUSurfaceTarget does not match the active SerenaGPUBackend")
    }
    guard handle.isConfigured else {
      damagePlanner.invalidate()
      renderer.invalidateRetainedState()
      lastSubmitTimings = GPUSubmitTimings(wasSkipped: true)
      return .needsReconfigure
    }
    var surfaceGlobals = globals
    surfaceGlobals.viewport = SIMD2(Float(handle.width), Float(handle.height))
    if handle.lifecycle.needsFreshPresent { damagePlanner.invalidate() }
    let (_, _, zeroArea, skipped, plan) = try prepareFrame(
      renderer, globals: surfaceGlobals, instances: instances)
    if zeroArea || (skipped && !handle.lifecycle.needsFreshPresent) {
      lastSubmitTimings = GPUSubmitTimings(wasSkipped: skipped && !zeroArea)
      return .presented
    }
    do {
      let status = try renderer.presentSurface(
        handle,
        clearColor: referenceBackend.clearColor,
        globals: surfaceGlobals,
        instances: instances,
        layerPlan: plan.layerPlan,
        retainedLayerIDs: retainedLayerTargetIDs,
        keptDraw: plan.keptDraw,
        variant: shaderVariantState.activeVariant,
        pinnedEnabled: pinnedPipelinesEnabled,
        effectPayloads: effectPayloads
      )
      lastSubmitTimings = renderer.lastSubmitTimings
      if status == .skippedOccluded || status == .needsReconfigure {
        damagePlanner.invalidate()
      }
      return status
    } catch {
      damagePlanner.invalidate()
      throw error
    }
  }
}

extension SerenaGPUBackend {
  internal func stepShaderVariantIfNeeded(
    _ renderer: (some GPUHardwareRenderer)?, instances: Span<GPUInstance>
  ) {
    var wantsOutlines = false
    var wantsLCD = false
    for idx in 0..<instances.count {
      let inst = instances[idx]
      guard PinnedSpanPlanner.decodeKind(inst) == .glyph else { continue }
      if inst.radii.w > 0.0 {
        wantsOutlines = true
        if inst.border.w >= 1.5 && inst.border.w < 2.5 { wantsLCD = true }
      } else if inst.radii.x > 0.5 {
        wantsOutlines = true
        wantsLCD = true
      }
    }
    if wantsLCD {
      driveVariantMachine(renderer, event: .lcdRequested)
    } else if wantsOutlines {
      driveVariantMachine(renderer, event: .outlinesRequested)
    }
  }

  private func driveVariantMachine(
    _ renderer: (some GPUHardwareRenderer)?, event: ShaderVariantMachine.Event
  ) {
    variants.drain(event) { effect in
      switch effect {
      case .compileWindfoil(let attempt):
        do {
          if let renderer {
            try renderer.compileVariant(.windfoil)
          } else if ShaderComposer.windfoilWGSL().isEmpty {
            return .windfoilFailed(attempt: attempt, reason: "empty windfoil WGSL")
          }
          return .windfoilBuilt(attempt: attempt, source: .compiledWGSL)
        } catch {
          return .windfoilFailed(attempt: attempt, reason: "\(error)")
        }
      case .compileLCD(let attempt):
        guard adapterInfo.supportsDualSourceBlending else {
          return .lcdFailed(attempt: attempt, reason: "dual-source blending unsupported")
        }
        do {
          try renderer?.compileVariant(.lcdDualSource)
          return .lcdBuilt(attempt: attempt)
        } catch {
          return .lcdFailed(attempt: attempt, reason: "\(error)")
        }
      case .adoptWindfoil, .adoptLCD, .fallbackToClassic,
        .fallbackToGrayscaleWindfoil, .resetPipelines:
        return nil
      }
    }
  }
}
