package import SerenaCore
package import SerenaLayout
internal import SerenaRender

/// A second transparent swapchain for in-window controls above native child surfaces.
/// The two draws share one sampled scene, atlas, shader table and command queue. The
/// foreground has its own balanced layer stream and samples native glass in the host.
@RenderActor
internal final class FrontChromePass {
  var layer: NativeSurfaceHandle?
  var publish: (@Sendable ([FrontChromeRegion]) -> Void)?
  var hasChildren = false
  var presenting = false
  var activeRoot: NodeID?
  var travelLayers = 0..<0
  var ancestorOpacity: Float = 1
  var ancestorLayers = 0
  var instances = UniqueArray<GPUInstance>()
  var hits: [HitEntry] = []
  var regions: [FrontChromeRegion] = []
  private var published: [FrontChromeRegion] = []
  private var target: GPUSurfaceTarget?

  var enabled: Bool { presenting && hasChildren && publish != nil }

  func begin() {
    instances.removeAll()
    hits.removeAll(keepingCapacity: true)
    regions.removeAll(keepingCapacity: true)
  }

  func clear() {
    if !published.isEmpty { publish?([]) }
    published = []
    target = nil
    begin()
  }

  func publishRegions() {
    guard published != regions else { return }
    published = regions
    publish?(published)
    regions = []
  }

  func present(
    backend: any RenderPipelineBackend, globals: GlobalsUniform, effects: EffectFrame,
    width: Int, height: Int, mode: SurfacePresentMode
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    guard !regions.isEmpty else {
      if !published.isEmpty { clear() }
      return .presented
    }
    publishRegions()
    guard let layer else { return .presented }
    if target == nil {
      target = try backend.createSurfaceTarget(
        descriptor: .metalLayer(layer), width: width, height: height,
        presentMode: mode, transparent: true
      )
    }
    guard var surface = target.take() else { return .needsReconfigure }
    if surface.width != width || surface.height != height {
      try surface.resize(width: width, height: height)
    }
    let clear = backend.clearColor
    backend.clearColor = .zero
    // Damage and the retained linear render target refer to the most recent draw.
    // Neither may flow from the opaque scene into the transparent scene or back.
    backend.invalidateDamage()
    defer {
      backend.clearColor = clear
      backend.invalidateDamage()
    }
    let status = try Self.submit(
      to: &surface, using: backend, globals: globals, instances: instances, effects: effects
    )
    if status != .needsReconfigure { target = consume surface }
    return status
  }

  private static func submit(
    to surface: inout GPUSurfaceTarget, using backend: any RenderPipelineBackend,
    globals: GlobalsUniform, instances: borrowing UniqueArray<GPUInstance>,
    effects: EffectFrame
  ) throws(SerenaGPUError) -> SurfaceFrameStatus {
    try surface.renderAndPresent(
      using: backend, globals: globals, instances: instances.span, effects: effects
    )
  }
}

extension RenderPipeline {
  package func updateChildVisibility(_ visible: Bool, matchingCommit: UInt64) {
    guard latestCommitID == matchingCommit else { return }
    encoder.chrome.hasChildren = visible
  }

  package func attachFrontChrome(
    layer: NativeSurfaceHandle?, publish: @escaping @Sendable ([FrontChromeRegion]) -> Void
  ) {
    encoder.chrome.clear()
    encoder.chrome.layer = layer
    encoder.chrome.publish = publish
  }
}

extension SceneEncoder {
  internal func startChrome(
    node: NodeID, transform: NodeTransformInfo, state: inout EncodeState
  ) {
    // Native glass and OS cutouts support axis-aligned rounded rectangles. Keep other
    // transforms in the ordinary scene instead of capturing their empty bounding corners.
    guard chrome.enabled, chrome.activeRoot == nil, transform.supportsNativeChrome else { return }
    chrome.activeRoot = node
    // Reopen ancestor layers on the foreground stream. Their transforms, clip,
    // opacity and blur otherwise only apply to siblings in the original stream.
    chrome.ancestorOpacity = 1
    chrome.ancestorLayers = chrome.travelLayers.count
    for index in chrome.travelLayers { chrome.instances.append(instanceBuffer[index]) }
    for frame in emitStackScratch where frame.openedLayer {
      let layer = instanceBuffer[frame.layerIndex]
      chrome.ancestorOpacity *= layer.fill.w
      chrome.instances.append(layer)
      chrome.ancestorLayers += 1
    }
    swap(&chrome.instances, &instanceBuffer)
    swap(&chrome.hits, &state.hits)
  }

  internal func finishChrome(node: NodeID, state: inout EncodeState) {
    guard chrome.activeRoot == node else { return }
    chrome.activeRoot = nil
    for _ in 0..<chrome.ancestorLayers { instanceBuffer.append(.layerEnd()) }
    swap(&chrome.instances, &instanceBuffer)
    swap(&chrome.hits, &state.hits)
  }

  /// Backends with native child cutouts draw chrome last on the parent drawable.
  /// Keep its picking order and instance ranges in sync with that final paint order.
  internal func appendChrome(state: inout EncodeState) {
    if chrome.layer == nil && !chrome.instances.isEmpty {
      let offset = instanceBuffer.count
      for index in 0..<chrome.instances.count { instanceBuffer.append(chrome.instances[index]) }
      for index in chrome.hits.indices {
        let range = chrome.hits[index].instanceRange
        chrome.hits[index].instanceRange = (range.lowerBound + offset)..<(range.upperBound + offset)
      }
    }
    if !chrome.hits.isEmpty { state.hits.append(contentsOf: chrome.hits) }
  }

  /// Only the window compositor can sample the native sibling behind glass. Do not
  /// evaluate a backdrop shader against the clear foreground drawable.
  internal func collectChrome(
    payload: PresentedNodePayload, rect: LayoutRect,
    context: EmitContext, transform: NodeTransformInfo, radius: Float, opacity: Float,
    allowsHitTesting: Bool, blur: Double
  ) -> Bool {
    guard let root = chrome.activeRoot, transform.supportsNativeChrome else { return false }
    let glass = payload.visual.effectSpec?.kind == .liquidGlass || blur > 0
    let isRoot = root == payload.nodeID
    if (isRoot || glass) && rect.width > 0 && rect.height > 0 {
      var clip = context.transform.bounds(of: context.clipPt)
      for ancestor in context.ancestorClips {
        clip = AppSession.intersectRect(clip, ancestor.transform.bounds(of: ancestor.rect))
      }
      let world = transform.worldTransform
      let sx = (world.a * world.a + world.b * world.b).squareRoot()
      let sy = (world.c * world.c + world.d * world.d).squareRoot()
      chrome.regions.append(
        FrontChromeRegion(
          rect: world.bounds(of: rect), clip: clip, radius: radius * min(sx, sy),
          opacity: opacity * chrome.ancestorOpacity,
          glass: glass, input: isRoot && allowsHitTesting
        )
      )
    }
    return glass && chrome.layer != nil
  }
}

extension NodeTransformInfo {
  fileprivate var supportsNativeChrome: Bool {
    worldTransform.preservesAxes && ancestorClips.allSatisfy { $0.transform.preservesAxes }
  }
}

extension HitTransform {
  fileprivate var preservesAxes: Bool {
    (abs(b) <= 1e-5 && abs(c) <= 1e-5) || (abs(a) <= 1e-5 && abs(d) <= 1e-5)
  }

  fileprivate func bounds(of rect: LayoutRect) -> LayoutRect {
    guard !isIdentity else { return rect }
    let center = apply(to: SIMD2(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5))
    let width = abs(a) * rect.width + abs(c) * rect.height
    let height = abs(b) * rect.width + abs(d) * rect.height
    return LayoutRect(
      x: center.x - width * 0.5, y: center.y - height * 0.5, width: width, height: height
    )
  }
}
