import SerenaCore
public import SerenaRef
package import SerenaRender

extension SerenaGPUBackend {
  /// Toggles CoreAnimation transaction-synchronized presentation (`presentsWithTransaction`)
  /// on the underlying hardware renderer during macOS live resize.
  public mutating func setPresentsWithTransaction(_ enabled: Bool) {
    presentsWithTransaction = enabled
    hardwareRenderer?.setPresentsWithTransaction(enabled)
  }

  /// Toggles transaction-synchronized presentation on both the renderer and an attached surface.
  public mutating func setPresentsWithTransaction(
    _ enabled: Bool,
    on surface: borrowing GPUSurfaceTarget
  ) {
    presentsWithTransaction = enabled
    hardwareRenderer?.setPresentsWithTransaction(enabled, on: surface.storage)
  }

  /// Number of currently registered RGBA8 image atlas pages.
  public var imageCount: Int { referenceBackend.imageCount }

  /// Replaces the RGBA8 image atlas page at `index` in-place (overwriting the GPU texture without
  /// reallocating when dimensions match) and invalidates retained partial-damage state.
  public mutating func replaceImage(at index: Int, _ image: RGBA8Framebuffer) {
    guard index >= 0 && index < referenceBackend.imageCount else {
      return
    }
    damagePlanner.invalidate()
    hardwareRenderer?.invalidateRetainedState()
    if let renderer = hardwareRenderer {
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
  public mutating func truncateImages(to count: Int) {
    let clamped = max(count, 0)
    guard clamped < referenceBackend.imageCount else {
      return
    }
    damagePlanner.invalidate()
    hardwareRenderer?.invalidateRetainedState()
    hardwareRenderer?.truncateImages(to: clamped)
    referenceBackend.truncateImages(to: clamped)
  }

  /// Number of currently registered R8 glyph atlas pages.
  public var glyphPageCount: Int { referenceBackend.glyphPageCount }

  /// Replaces the R8 glyph atlas page at `index` in-place (overwriting the GPU texture without
  /// reallocating when dimensions match) and invalidates retained partial-damage state.
  public mutating func replaceGlyphPage(at index: Int, _ page: GlyphPage) {
    guard index >= 0 && index < referenceBackend.glyphPageCount else {
      return
    }
    damagePlanner.invalidate()
    hardwareRenderer?.invalidateRetainedState()
    if let renderer = hardwareRenderer {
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
  public mutating func truncateGlyphPages(to count: Int) {
    let clamped = max(count, 0)
    guard clamped < referenceBackend.glyphPageCount else {
      return
    }
    damagePlanner.invalidate()
    hardwareRenderer?.invalidateRetainedState()
    hardwareRenderer?.truncateGlyphPages(to: clamped)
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
  package mutating func submitAndVerifyParity(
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

  internal mutating func presentToSurface(
    _ storage: GPUSurfaceTarget.Storage,
    globals: GlobalsUniform,
    instances: Span<GPUInstance>,
    effectPayloads: [GPUEffectPayload] = []
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    lastSubmitTimings = .zero
    guard let renderer = hardwareRenderer else {
      throw .hardwareUnavailable("Real GPU device is required for surface presentation")
    }
    guard renderer.acceptsSurface(storage) else {
      throw .surfaceError("GPUSurfaceTarget does not match the active SerenaGPUBackend")
    }
    guard storage.isConfigured && storage.width > 0 && storage.height > 0 else {
      storage.needsFreshPresent = true
      damagePlanner.invalidate()
      renderer.invalidateRetainedState()
      lastSubmitTimings = GPUSubmitTimings(wasSkipped: true)
      return .needsReconfigure
    }
    var surfaceGlobals = globals
    surfaceGlobals.viewport = SIMD2(Float(storage.width), Float(storage.height))
    if storage.needsFreshPresent { damagePlanner.invalidate() }
    let (_, _, zeroArea, skipped, plan) = try prepareFrame(
      globals: surfaceGlobals, instances: instances)
    if zeroArea || (skipped && !storage.needsFreshPresent) {
      lastSubmitTimings = GPUSubmitTimings(wasSkipped: skipped && !zeroArea)
      return .presented
    }
    do {
      let status = try renderer.presentSurface(
        storage,
        clearColor: referenceBackend.clearColor,
        globals: surfaceGlobals,
        instances: instances,
        layerPlan: plan.layerPlan,
        retainedLayerIDs: retainedLayerTargetIDs,
        keptDraw: plan.keptDraw,
        variant: variantState.activeVariant,
        pinnedEnabled: pinnedPipelinesEnabled,
        effectPayloads: effectPayloads
      )
      applySurfacePresentStatus(status, storage: storage, renderer: renderer)
      return status
    } catch {
      storage.needsFreshPresent = true
      damagePlanner.invalidate()
      renderer.invalidateRetainedState()
      throw error
    }
  }

  private mutating func applySurfacePresentStatus(
    _ status: SurfaceFrameStatus,
    storage: GPUSurfaceTarget.Storage,
    renderer: any GPUHardwareRenderer
  ) {
    switch status {
    case .presented:
      storage.needsFreshPresent = false
      lastSubmitTimings = renderer.lastSubmitTimings
    case .suboptimalPresented:
      storage.needsFreshPresent = true
      lastSubmitTimings = renderer.lastSubmitTimings
    case .skippedOccluded, .needsReconfigure:
      storage.needsFreshPresent = true
      lastSubmitTimings = GPUSubmitTimings(wasSkipped: true)
      damagePlanner.invalidate()
      renderer.invalidateRetainedState()
    }
  }
}

extension SerenaGPUBackend {
  internal mutating func stepShaderVariantIfNeeded(instances: Span<GPUInstance>) {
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
      driveVariantMachine(event: .lcdRequested)
    } else if wantsOutlines {
      driveVariantMachine(event: .outlinesRequested)
    }
  }

  private mutating func driveVariantMachine(event: ShaderVariantMachine.Event) {
    var queue: [ShaderVariantMachine.Event] = [event]
    while !queue.isEmpty {
      let nextEvent = queue.removeFirst()
      let effects = ShaderVariantMachine.step(
        state: &variantState, sequence: &variantSequence, event: nextEvent
      )
      effects.forEachEffect { effect in
        switch effect {
        case .compileWindfoil(let attempt):
          if let renderer = hardwareRenderer {
            do {
              try renderer.compileVariant(.windfoil)
              queue.append(.windfoilBuilt(attempt: attempt, source: .compiledWGSL))
            } catch {
              queue.append(.windfoilFailed(attempt: attempt, reason: "\(error)"))
            }
          } else {
            let wgsl = ShaderComposer.windfoilWGSL()
            queue.append(
              wgsl.isEmpty
                ? .windfoilFailed(attempt: attempt, reason: "empty windfoil WGSL")
                : .windfoilBuilt(attempt: attempt, source: .compiledWGSL)
            )
          }
        case .compileLCD(let attempt):
          if !adapterInfo.supportsDualSourceBlending {
            queue.append(.lcdFailed(attempt: attempt, reason: "dual-source blending unsupported"))
          } else if let renderer = hardwareRenderer {
            do {
              try renderer.compileVariant(.lcdDualSource)
              queue.append(.lcdBuilt(attempt: attempt))
            } catch {
              queue.append(.lcdFailed(attempt: attempt, reason: "\(error)"))
            }
          } else {
            queue.append(.lcdBuilt(attempt: attempt))
          }
        case .adoptWindfoil, .adoptLCD, .fallbackToClassic,
          .fallbackToGrayscaleWindfoil, .resetPipelines:
          break
        }
      }
    }
  }
}
