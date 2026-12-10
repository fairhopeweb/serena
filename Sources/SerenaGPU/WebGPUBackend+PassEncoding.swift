import SerenaCore
public import SerenaRef
package import SerenaRender

private struct PassSegment {
  let range: Range<Int>
  let isLayerComposite: Bool
}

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
    defer { stagingPool.retire(completedFence: frameCounter) }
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
  func buildBindGroups(layerPlan: LayerFramePlan) -> [GPUBindGroupDescriptor] {
    let baseBindings = variantState.activeVariant == .classic ? 4 : 5
    var groups = [
      GPUBindGroupDescriptor(groupIndex: 0, label: "uber.base", bindingCount: baseBindings)
    ]
    if layerPlan.hasIsolatedLayers {
      groups.append(
        GPUBindGroupDescriptor(groupIndex: 0, label: "layer.composite", bindingCount: baseBindings)
      )
    }
    return groups
  }

  func buildLayerPasses(layerPlan: LayerFramePlan) -> [GPULayerPass] {
    var passes: [GPULayerPass] = []
    for scope in layerPlan.scopes {
      if case .render(let rect, let targetID, let cacheKey) = scope.disposition {
        let childStart = min(scope.beginIndex + 1, scope.endIndex)
        passes.append(
          GPULayerPass(
            scopeIndex: scope.index,
            targetID: targetID,
            rect: rect,
            instanceRange: childStart..<scope.endIndex,
            blurSigma: scope.blurSigma,
            isAdditive: scope.isAdditive,
            cacheKey: cacheKey
          )
        )
      }
    }
    return passes
  }

  func buildDrawCalls(
    instances: Span<GPUInstance>,
    viewportWidth: Int,
    viewportHeight: Int,
    viewport: SIMD2<Float>,
    layerPlan: LayerFramePlan,
    keptDraw: KeptDraw,
    layerPasses: [GPULayerPass]
  ) -> [GPUDrawCall] {
    var calls: [GPUDrawCall] = []
    let variant = variantState.activeVariant
    let maxDim = adapterInfo.maxTextureDimension2D
    let scopeByBegin = Dictionary(
      uniqueKeysWithValues: layerPlan.scopes.map { ($0.beginIndex, $0.index) })
    let splitIndices = Set(layerPlan.splits.map(\.instanceIndex))

    for pass in layerPasses {
      let scissor = PixelRect(
        x0: 0,
        y0: 0,
        x1: clampedInt(pass.rect.z.rounded(.up), min: 0, max: maxDim),
        y1: clampedInt(pass.rect.w.rounded(.up), min: 0, max: maxDim)
      )
      let passSegments = collectPassSegments(
        instances: instances,
        range: pass.instanceRange,
        scopes: layerPlan.scopes,
        scopeByBegin: scopeByBegin,
        splitIndices: splitIndices
      )
      for seg in passSegments where !seg.range.isEmpty {
        calls.append(
          GPUDrawCall(
            pipeline: .generalUber,
            shaderVariant: variant,
            bindGroupIndex: 0,
            instanceRange: seg.range,
            scissorRect: scissor,
            targetID: pass.targetID
          )
        )
      }
    }

    guard !instances.isEmpty else { return calls }
    let rootSegments = collectPassSegments(
      instances: instances,
      range: 0..<instances.count,
      scopes: layerPlan.scopes,
      scopeByBegin: scopeByBegin,
      splitIndices: splitIndices
    )
    let fullScissor = PixelRect(x0: 0, y0: 0, x1: viewportWidth, y1: viewportHeight)
    switch keptDraw {
    case .whole:
      appendRootSegments(
        instances: instances, segments: rootSegments, scissor: fullScissor, into: &calls)
    case .partial(let rects):
      if rects.isEmpty { return calls }
      let culled = DamagePlanner.cullInstances(
        instances: instances, to: rects, viewport: viewport)
      for (rectIdx, rect) in rects.enumerated() {
        for culledRange in culled[rectIdx] {
          let clipped = clipSegments(rootSegments, to: culledRange)
          appendRootSegments(instances: instances, segments: clipped, scissor: rect, into: &calls)
        }
      }
    }
    return calls
  }

  private func collectPassSegments(
    instances: Span<GPUInstance>,
    range: Range<Int>,
    scopes: [PlannedLayerScope],
    scopeByBegin: [Int: Int],
    splitIndices: Set<Int>
  ) -> [PassSegment] {
    let lo = min(max(range.lowerBound, 0), instances.count)
    let hi = min(max(range.upperBound, lo), instances.count)
    var segments: [PassSegment] = []
    var runStart: Int?
    var cursor = lo

    func flushRun(upTo end: Int) {
      if let start = runStart, start < end {
        segments.append(PassSegment(range: start..<end, isLayerComposite: false))
      }
      runStart = nil
    }

    while cursor < hi {
      if let scopeIdx = scopeByBegin[cursor] {
        let scope = scopes[scopeIdx]
        flushRun(upTo: cursor)
        switch scope.disposition {
        case .skip:
          cursor = min(scope.endIndex + 1, hi)
        case .render, .cached:
          segments.append(PassSegment(range: cursor..<(cursor + 1), isLayerComposite: true))
          cursor = min(scope.endIndex + 1, hi)
        case .inline:
          cursor += 1
        }
      } else if PinnedSpanPlanner.decodeKind(instances[cursor]) == .layerEnd
        || splitIndices.contains(cursor)
      {
        flushRun(upTo: cursor)
        cursor += 1
      } else {
        if runStart == nil { runStart = cursor }
        cursor += 1
      }
    }
    flushRun(upTo: hi)
    return segments
  }

  private func clipSegments(
    _ segments: [PassSegment],
    to window: Range<Int>
  ) -> [PassSegment] {
    var out: [PassSegment] = []
    for seg in segments {
      let lo = max(seg.range.lowerBound, window.lowerBound)
      let hi = min(seg.range.upperBound, window.upperBound)
      if lo < hi {
        out.append(PassSegment(range: lo..<hi, isLayerComposite: seg.isLayerComposite))
      }
    }
    return out
  }

  private func appendRootSegments(
    instances: Span<GPUInstance>,
    segments: [PassSegment],
    scissor: PixelRect,
    into calls: inout [GPUDrawCall]
  ) {
    let variant = variantState.activeVariant
    for seg in segments where !seg.range.isEmpty {
      if seg.isLayerComposite {
        calls.append(
          GPUDrawCall(
            pipeline: .generalUber,
            shaderVariant: variant,
            bindGroupIndex: 0,
            instanceRange: seg.range,
            scissorRect: scissor,
            targetID: nil
          )
        )
      } else {
        appendRootSpanDraws(instances: instances, range: seg.range, scissor: scissor, into: &calls)
      }
    }
  }

  private func appendRootSpanDraws(
    instances: Span<GPUInstance>,
    range: Range<Int>,
    scissor: PixelRect,
    into calls: inout [GPUDrawCall]
  ) {
    let variant = variantState.activeVariant
    let spanPlan = PinnedSpanPlanner.plan(
      instances: instances,
      range: range,
      pinnedAvailable: pinnedPipelinesEnabled && variant == .windfoil,
      isMainFrameTarget: true,
      isLCDDualSource: variant == .lcdDualSource
    )
    switch spanPlan {
    case .singleUber(let fullRange):
      if !fullRange.isEmpty {
        calls.append(
          GPUDrawCall(
            pipeline: .generalUber,
            shaderVariant: variant,
            bindGroupIndex: 0,
            instanceRange: fullRange,
            scissorRect: scissor,
            targetID: nil
          )
        )
      }
    case .pinnedRuns(let runs):
      for run in runs {
        calls.append(
          GPUDrawCall(
            pipeline: run.pipeline,
            shaderVariant: variant,
            bindGroupIndex: 0,
            instanceRange: run.range,
            scissorRect: scissor,
            targetID: nil
          )
        )
      }
    }
  }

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
