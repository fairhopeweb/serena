public import SerenaRender

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(ucrt)
  private import ucrt
#endif

private protocol TileTarget {
  mutating func blendPixel(x: Int, y: Int, source: SIMD4<Float>)
}

private struct RGBA8StripTarget: TileTarget {
  var framebuffer: RGBA8Framebuffer
  let stripOriginY: Int
  let srgbTarget: Bool

  mutating func blendPixel(x: Int, y: Int, source: SIMD4<Float>) {
    framebuffer.blendOver(x: x, y: y - stripOriginY, source: source, srgbTarget: srgbTarget)
  }
}

private struct LinearTarget: TileTarget {
  var framebuffer: LinearFramebuffer
  let additive: Bool

  mutating func blendPixel(x: Int, y: Int, source: SIMD4<Float>) {
    framebuffer.blendOver(x: x, y: y, source: source, additive: additive)
  }
}

private struct LocalScratch {
  var buffer: LinearFramebuffer
  var begin: GPUInstance
  var clip: ClipEvaluator
  var additive: Bool
  var dirty: Bool
}

/// Deterministic 64×32 tiled CPU rasterizer mirroring Serena's GPU uber-quad pipeline.
public enum TiledRasterizer {
  public static let tileWidth = 64
  public static let tileHeight = 32

  /// Synchronously rasterizes `instances` into `framebuffer` using 64×32 tile binning.
  public static func render(
    into framebuffer: inout RGBA8Framebuffer,
    clearColor: SIMD4<Float> = .zero,
    globals: GlobalsUniform,
    instances: [GPUInstance],
    resources: AtlasResources = AtlasResources()
  ) {
    let srgbTarget = globals.flags.x <= 0.5
    framebuffer.clear(linear: clearColor, srgbEncode: srgbTarget)
    guard framebuffer.width > 0 && framebuffer.height > 0 && !instances.isEmpty else { return }

    let plan = TilePlanner.buildPlan(
      width: framebuffer.width, height: framebuffer.height, origin: .zero,
      globals: globals, instances: instances, resources: resources
    )
    var backdrops: [PreparedBackdrop] = []
    var target = RGBA8StripTarget(framebuffer: framebuffer, stripOriginY: 0, srgbTarget: srgbTarget)

    for phase in plan.phases {
      for tileRow in 0..<phase.tileRows {
        for tileCol in 0..<phase.tileCols {
          let opIndices = phase.tileOps[tileRow * phase.tileCols + tileCol]
          if opIndices.isEmpty { continue }
          let rect = tileBounds(
            col: tileCol, row: tileRow, width: target.framebuffer.width,
            height: target.framebuffer.height
          )
          rasterizeTile(
            into: &target, origin: .zero, tileRect: rect, opIndices: opIndices,
            phaseOps: phase.ops, layers: plan.prerenderedLayers, backdrops: backdrops,
            globals: globals, resources: resources
          )
        }
      }
      if let blurInst = phase.backdropAfter {
        backdrops.append(
          captureBackdrop(from: target.framebuffer, instance: blurInst, srgbDecode: srgbTarget))
      }
    }
    framebuffer = target.framebuffer
  }

  /// Parallel tiled CPU rasterizer dispatching disjoint 32-pixel tile rows concurrently via
  /// `@concurrent` `TaskGroup` tasks. Output is bit-exact with synchronous `render(...)`.
  public static func renderParallel(
    width: Int,
    height: Int,
    clearColor: SIMD4<Float> = .zero,
    globals: GlobalsUniform,
    instances: [GPUInstance],
    resources: AtlasResources = AtlasResources()
  ) async -> RGBA8Framebuffer {
    let srgbTarget = globals.flags.x <= 0.5
    var framebuffer = RGBA8Framebuffer(width: width, height: height)
    framebuffer.clear(linear: clearColor, srgbEncode: srgbTarget)
    guard width > 0 && height > 0 && !instances.isEmpty else { return framebuffer }

    let plan = TilePlanner.buildPlan(
      width: width, height: height, origin: .zero,
      globals: globals, instances: instances, resources: resources
    )
    var backdrops: [PreparedBackdrop] = []
    let rowByteStride = width * 4

    for phase in plan.phases {
      let currentBackdrops = backdrops
      let snapshotBytes = framebuffer.bytes
      let strips: [(Int, [UInt8])] = await withTaskGroup(of: (Int, [UInt8]).self) { group in
        for tileRow in 0..<phase.tileRows {
          let y0 = tileRow * tileHeight
          let y1 = min(y0 + tileHeight, height)
          let initialStrip = Array(snapshotBytes[(y0 * rowByteStride)..<(y1 * rowByteStride)])
          group.addTask {
            await renderStrip(
              tileRow: tileRow, y0: y0, stripHeight: y1 - y0, width: width,
              initialBytes: initialStrip, phase: phase, layers: plan.prerenderedLayers,
              backdrops: currentBackdrops, globals: globals, resources: resources,
              srgbTarget: srgbTarget
            )
          }
        }
        var results: [(Int, [UInt8])] = []
        results.reserveCapacity(phase.tileRows)
        for await item in group {
          results.append(item)
        }
        return results
      }
      for (tileRow, stripBytes) in strips {
        let start = tileRow * tileHeight * rowByteStride
        framebuffer.bytes.replaceSubrange(start..<(start + stripBytes.count), with: stripBytes)
      }
      if let blurInst = phase.backdropAfter {
        backdrops.append(
          captureBackdrop(from: framebuffer, instance: blurInst, srgbDecode: srgbTarget))
      }
    }
    return framebuffer
  }

  @concurrent
  private static func renderStrip(
    tileRow: Int,
    y0: Int,
    stripHeight: Int,
    width: Int,
    initialBytes: [UInt8],
    phase: RasterPhase,
    layers: [PrerenderedLayer],
    backdrops: [PreparedBackdrop],
    globals: GlobalsUniform,
    resources: AtlasResources,
    srgbTarget: Bool
  ) async -> (Int, [UInt8]) {
    var target = RGBA8StripTarget(
      framebuffer: RGBA8Framebuffer(width: width, height: stripHeight, bytes: initialBytes),
      stripOriginY: y0,
      srgbTarget: srgbTarget
    )
    let y1 = y0 + stripHeight
    for tileCol in 0..<phase.tileCols {
      let opIndices = phase.tileOps[tileRow * phase.tileCols + tileCol]
      if opIndices.isEmpty { continue }
      let x0 = tileCol * tileWidth
      let tileRect = PixelRect(x0: x0, y0: y0, x1: min(x0 + tileWidth, width), y1: y1)
      rasterizeTile(
        into: &target, origin: .zero, tileRect: tileRect, opIndices: opIndices,
        phaseOps: phase.ops, layers: layers, backdrops: backdrops,
        globals: globals, resources: resources
      )
    }
    return (tileRow, target.framebuffer.bytes)
  }

  static func renderLinear(
    width: Int,
    height: Int,
    origin: SIMD2<Float>,
    additiveTarget: Bool,
    globals: GlobalsUniform,
    instances: [GPUInstance],
    resources: AtlasResources
  ) -> LinearFramebuffer {
    var target = LinearTarget(
      framebuffer: LinearFramebuffer(width: width, height: height),
      additive: additiveTarget
    )
    guard width > 0 && height > 0 && !instances.isEmpty else { return target.framebuffer }
    let plan = TilePlanner.buildPlan(
      width: width, height: height, origin: origin,
      globals: globals, instances: instances, resources: resources
    )
    var backdrops: [PreparedBackdrop] = []

    for phase in plan.phases {
      for tileRow in 0..<phase.tileRows {
        for tileCol in 0..<phase.tileCols {
          let opIndices = phase.tileOps[tileRow * phase.tileCols + tileCol]
          if opIndices.isEmpty { continue }
          let rect = tileBounds(col: tileCol, row: tileRow, width: width, height: height)
          rasterizeTile(
            into: &target, origin: origin, tileRect: rect, opIndices: opIndices,
            phaseOps: phase.ops, layers: plan.prerenderedLayers, backdrops: backdrops,
            globals: globals, resources: resources
          )
        }
      }
      if let blurInst = phase.backdropAfter {
        backdrops.append(
          captureBackdropFromLinear(target.framebuffer, origin: origin, instance: blurInst))
      }
    }
    return target.framebuffer
  }

  // MARK: - Unified Per-Tile Execution

  private static func rasterizeTile<Target: TileTarget>(
    into target: inout Target,
    origin: SIMD2<Float>,
    tileRect: PixelRect,
    opIndices: [Int],
    phaseOps: [TileOp],
    layers: [PrerenderedLayer],
    backdrops: [PreparedBackdrop],
    globals: GlobalsUniform,
    resources: AtlasResources
  ) {
    var stack: [LocalScratch] = []

    @inline(__always)
    func emit(x: Int, y: Int, color: SIMD4<Float>) {
      if stack.isEmpty {
        target.blendPixel(x: x, y: y, source: color)
      } else {
        let topIdx = stack.count - 1
        stack[topIdx].buffer.blendOver(
          x: x - tileRect.x0, y: y - tileRect.y0, source: color, additive: stack[topIdx].additive
        )
        stack[topIdx].dirty = true
      }
    }

    for opIdx in opIndices {
      switch phaseOps[opIdx] {
      case .openLocalLayer(let begin, let clip, let additive, _):
        stack.append(
          LocalScratch(
            buffer: LinearFramebuffer(width: tileRect.width, height: tileRect.height),
            begin: begin, clip: clip, additive: additive, dirty: false
          )
        )

      case .closeLocalLayer(_, _, _, let bounds):
        guard let top = stack.popLast(), top.dirty else { continue }
        let region = bounds.intersected(with: tileRect)
        let opacity = UberSDF.clamp01(top.begin.fill.w)
        for y in region.y0..<region.y1 {
          let wy = Float(y) + 0.5 + origin.y
          for x in region.x0..<region.x1 {
            var src = top.buffer.pixel(x: x - tileRect.x0, y: y - tileRect.y0)
            if src == .zero { continue }
            if top.additive {
              src = src.clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 1.0))
            }
            let p = SIMD2(Float(x) + 0.5 + origin.x, wy)
            let mask =
              opacity * top.clip.alpha(at: p) * UberSDF.holeAlpha(at: p, hole: top.begin.radii)
            if mask > 0.0 { emit(x: x, y: y, color: src * mask) }
          }
        }

      case .primitive(let inst, let kind, let clip, let bounds):
        let region = bounds.intersected(with: tileRect)
        for y in region.y0..<region.y1 {
          let wy = Float(y) + 0.5 + origin.y
          for x in region.x0..<region.x1 {
            let p = SIMD2(Float(x) + 0.5 + origin.x, wy)
            let color = UberSDF.evaluateUnclipped(
              instance: inst, kind: kind, at: p, globals: globals, resources: resources
            )
            if color == .zero { continue }
            let a = clip.alpha(at: p)
            if a > 0.0 { emit(x: x, y: y, color: color * a) }
          }
        }

      case .compositeLayer(let layerID, let clip, let bounds):
        let layer = layers[layerID]
        let region = bounds.intersected(with: tileRect)
        for y in region.y0..<region.y1 {
          let wy = Float(y) + 0.5 + origin.y
          for x in region.x0..<region.x1 {
            let out = samplePrerenderedLayer(
              layer, clip: clip, at: SIMD2(Float(x) + 0.5 + origin.x, wy))
            if out != .zero { emit(x: x, y: y, color: out) }
          }
        }

      case .compositeBackdrop(let blurID, let clip, let bounds):
        let backdrop = backdrops[blurID]
        let region = bounds.intersected(with: tileRect)
        for y in region.y0..<region.y1 {
          let wy = Float(y) + 0.5 + origin.y
          for x in region.x0..<region.x1 {
            let out = sampleBackdropComposite(
              backdrop, clip: clip, at: SIMD2(Float(x) + 0.5 + origin.x, wy))
            if out != .zero { emit(x: x, y: y, color: out) }
          }
        }
      }
    }
  }
}

extension TiledRasterizer {
  private static func tileBounds(col: Int, row: Int, width: Int, height: Int) -> PixelRect {
    let x0 = col * tileWidth
    let y0 = row * tileHeight
    return PixelRect(
      x0: x0, y0: y0, x1: min(x0 + tileWidth, width), y1: min(y0 + tileHeight, height))
  }

  private static func samplePrerenderedLayer(
    _ layer: PrerenderedLayer,
    clip: ClipEvaluator,
    at p: SIMD2<Float>
  ) -> SIMD4<Float> {
    let angle = layer.begin.border.y.isFinite ? layer.begin.border.y : 0.0
    let sampled: SIMD4<Float>
    if angle != 0.0 {
      let pivot = SIMD2(layer.begin.border.z, layer.begin.border.w)
      let q = p - pivot
      let c = cosf(angle)
      let s = sinf(angle)
      let world = SIMD2(pivot.x + c * q.x + s * q.y, pivot.y + c * q.y - s * q.x)
      sampled = layer.buffer.sampleBilinearPixel(
        x: world.x - layer.origin.x - 0.5,
        y: world.y - layer.origin.y - 0.5,
        clampToEdge: false,
        saturateUnit: layer.additive
      )
    } else {
      let lx = UberSDF.clampedInt(
        (p.x - layer.origin.x).rounded(.down), min: -1, max: layer.buffer.width)
      let ly = UberSDF.clampedInt(
        (p.y - layer.origin.y).rounded(.down), min: -1, max: layer.buffer.height)
      sampled = layer.buffer.zeroExtendedPixel(x: lx, y: ly, saturateUnit: layer.additive)
    }
    if sampled == .zero { return .zero }
    let mask =
      UberSDF.clamp01(layer.begin.fill.w) * clip.alpha(at: p)
      * UberSDF.holeAlpha(at: p, hole: layer.begin.radii)
    return mask <= 0.0 ? .zero : (sampled * mask)
  }

  private static func captureBackdrop(
    from framebuffer: RGBA8Framebuffer,
    instance: GPUInstance,
    srgbDecode: Bool
  ) -> PreparedBackdrop {
    let sigma = (instance.params.x.isFinite && instance.params.x > 0.0) ? instance.params.x : 0.0
    let reach = min(sigma, 156.2) * 3.0 + 2.0
    let x0 = UberSDF.clampedInt(
      (instance.rect.x - reach).rounded(.down), min: 0, max: framebuffer.width)
    let y0 = UberSDF.clampedInt(
      (instance.rect.y - reach).rounded(.down), min: 0, max: framebuffer.height)
    let x1 = UberSDF.clampedInt(
      (instance.rect.x + instance.rect.z + reach).rounded(.up), min: x0, max: framebuffer.width
    )
    let y1 = UberSDF.clampedInt(
      (instance.rect.y + instance.rect.w + reach).rounded(.up), min: y0, max: framebuffer.height
    )
    let w = max(x1 - x0, 0)
    let h = max(y1 - y0, 0)
    var region = LinearFramebuffer(width: w, height: h)
    for y in 0..<h {
      for x in 0..<w {
        region.setPixel(
          x: x, y: y, framebuffer.linearPixel(x: x0 + x, y: y0 + y, srgbDecode: srgbDecode))
      }
    }
    let blurred = sigma > 0.05 ? region.dualFilterBlur(sigma: sigma) : region
    return PreparedBackdrop(
      origin: SIMD2(Float(x0), Float(y0)), buffer: blurred, instance: instance)
  }

  private static func captureBackdropFromLinear(
    _ target: LinearFramebuffer,
    origin: SIMD2<Float>,
    instance: GPUInstance
  ) -> PreparedBackdrop {
    let sigma = (instance.params.x.isFinite && instance.params.x > 0.0) ? instance.params.x : 0.0
    let reach = min(sigma, 156.2) * 3.0 + 2.0
    let x0 = UberSDF.clampedInt(
      (instance.rect.x - reach - origin.x).rounded(.down), min: 0, max: target.width)
    let y0 = UberSDF.clampedInt(
      (instance.rect.y - reach - origin.y).rounded(.down), min: 0, max: target.height)
    let x1 = UberSDF.clampedInt(
      (instance.rect.x + instance.rect.z + reach - origin.x).rounded(.up), min: x0,
      max: target.width
    )
    let y1 = UberSDF.clampedInt(
      (instance.rect.y + instance.rect.w + reach - origin.y).rounded(.up), min: y0,
      max: target.height
    )
    let w = max(x1 - x0, 0)
    let h = max(y1 - y0, 0)
    var region = LinearFramebuffer(width: w, height: h)
    for y in 0..<h {
      for x in 0..<w {
        region.setPixel(x: x, y: y, target.pixel(x: x0 + x, y: y0 + y))
      }
    }
    let blurred = sigma > 0.05 ? region.dualFilterBlur(sigma: sigma) : region
    return PreparedBackdrop(
      origin: SIMD2(origin.x + Float(x0), origin.y + Float(y0)), buffer: blurred, instance: instance
    )
  }

  private static func sampleBackdropComposite(
    _ backdrop: PreparedBackdrop,
    clip: ClipEvaluator,
    at p: SIMD2<Float>
  ) -> SIMD4<Float> {
    let i = backdrop.instance
    guard i.rect.z > 0.0 && i.rect.w > 0.0 else { return .zero }
    let half = SIMD2(i.rect.z * 0.5, i.rect.w * 0.5)
    let local = SIMD2(p.x - i.rect.x - half.x, p.y - i.rect.y - half.y)
    let cov =
      UberSDF.clamp01(0.5 - UberSDF.sdRounded(point: local, half: half, radii: i.radii))
      * clip.alpha(at: p) * UberSDF.clamp01(i.fill.w)
    if cov <= 0.0 { return .zero }
    let sampled = backdrop.buffer.sampleBilinearPixel(
      x: p.x - backdrop.origin.x - 0.5, y: p.y - backdrop.origin.y - 0.5, clampToEdge: true
    )
    return sampled * cov
  }
}

/// Pure-Swift CPU reference `RenderBackend` implementing Serena's 128-byte uber-quad ABI.
public struct SerenaRefBackend: RenderBackend, ~Copyable {
  public typealias BackendError = Never

  public var framebuffer: RGBA8Framebuffer
  public var clearColor: SIMD4<Float>
  public var atlasImages: [RGBA8Framebuffer]
  public var glyphPages: [GlyphPage]
  public var outlineStore: WindfoilOutlineStore?
  public var outlineEvaluator: (@Sendable (GPUInstance, SIMD2<Float>) -> Float)?

  public init(width: Int, height: Int, clearColor: SIMD4<Float> = .zero) {
    self.framebuffer = RGBA8Framebuffer(width: width, height: height)
    self.clearColor = clearColor
    self.atlasImages = []
    self.glyphPages = []
    self.outlineStore = nil
    self.outlineEvaluator = nil
  }

  public var imageCount: Int { atlasImages.count }

  public mutating func registerImage(_ image: RGBA8Framebuffer) -> Int {
    let index = atlasImages.count
    atlasImages.append(image)
    return index
  }

  public mutating func replaceImage(at index: Int, _ image: RGBA8Framebuffer) {
    guard index >= 0 && index < atlasImages.count else {
      return
    }
    atlasImages[index] = image
  }

  public mutating func truncateImages(to count: Int) {
    let clamped = max(count, 0)
    if clamped < atlasImages.count {
      atlasImages.removeSubrange(clamped..<atlasImages.count)
    }
  }

  public var glyphPageCount: Int { glyphPages.count }

  public mutating func registerGlyphPage(_ page: GlyphPage) -> Int {
    let index = glyphPages.count
    glyphPages.append(page)
    return index
  }

  public mutating func replaceGlyphPage(at index: Int, _ page: GlyphPage) {
    guard index >= 0 && index < glyphPages.count else {
      return
    }
    glyphPages[index] = page
  }

  public mutating func truncateGlyphPages(to count: Int) {
    let clamped = max(count, 0)
    if clamped < glyphPages.count {
      glyphPages.removeSubrange(clamped..<glyphPages.count)
    }
  }

  public mutating func submit(globals: GlobalsUniform, instances: Span<GPUInstance>) throws(Never) {
    var copied: [GPUInstance] = []
    copied.reserveCapacity(instances.count)
    for idx in 0..<instances.count {
      copied.append(instances[idx])
    }
    let resources = AtlasResources(
      images: atlasImages, glyphPages: glyphPages,
      outlineStore: outlineStore, outlineEvaluator: outlineEvaluator
    )
    TiledRasterizer.render(
      into: &framebuffer, clearColor: clearColor,
      globals: globals, instances: copied, resources: resources
    )
  }

  public mutating func submitParallel(globals: GlobalsUniform, instances: [GPUInstance]) async {
    let resources = AtlasResources(
      images: atlasImages, glyphPages: glyphPages,
      outlineStore: outlineStore, outlineEvaluator: outlineEvaluator
    )
    framebuffer = await TiledRasterizer.renderParallel(
      width: framebuffer.width, height: framebuffer.height,
      clearColor: clearColor, globals: globals, instances: instances, resources: resources
    )
  }
}
