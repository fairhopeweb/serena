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

/// Axis-aligned integer pixel rectangle `[x0, y0, x1, y1)`.
@frozen
public struct PixelRect: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var x0: Int
  public var y0: Int
  public var x1: Int
  public var y1: Int

  @inlinable
  public init(x0: Int, y0: Int, x1: Int, y1: Int) {
    self.x0 = x0
    self.y0 = y0
    self.x1 = x1
    self.y1 = y1
  }

  @inlinable public var isEmpty: Bool { x1 <= x0 || y1 <= y0 }
  @inlinable public var width: Int { max(x1 - x0, 0) }
  @inlinable public var height: Int { max(y1 - y0, 0) }

  @inlinable
  public func intersected(with other: Self) -> Self {
    Self(x0: max(x0, other.x0), y0: max(y0, other.y0), x1: min(x1, other.x1), y1: min(y1, other.y1))
  }
}

struct PrerenderedLayer: Sendable {
  let origin: SIMD2<Float>
  let buffer: LinearFramebuffer
  let begin: GPUInstance
  let additive: Bool
}

struct PreparedBackdrop: Sendable {
  let origin: SIMD2<Float>
  let buffer: LinearFramebuffer
  let instance: GPUInstance
}

enum TileOp: Sendable {
  case primitive(instance: GPUInstance, kind: PrimitiveKind, clip: ClipEvaluator, bounds: PixelRect)
  case openLocalLayer(begin: GPUInstance, clip: ClipEvaluator, additive: Bool, bounds: PixelRect)
  case closeLocalLayer(begin: GPUInstance, clip: ClipEvaluator, additive: Bool, bounds: PixelRect)
  case compositeLayer(layerIndex: Int, clip: ClipEvaluator, bounds: PixelRect)
  case compositeBackdrop(blurIndex: Int, clip: ClipEvaluator, bounds: PixelRect)

  var bounds: PixelRect {
    switch self {
    case .primitive(_, _, _, let b): return b
    case .openLocalLayer(_, _, _, let b): return b
    case .closeLocalLayer(_, _, _, let b): return b
    case .compositeLayer(_, _, let b): return b
    case .compositeBackdrop(_, _, let b): return b
    }
  }
}

struct RasterPhase: Sendable {
  let tileCols: Int
  let tileRows: Int
  let tileOps: [[Int]]
  let ops: [TileOp]
  let backdropAfter: GPUInstance?
}

struct FramePlan: Sendable {
  let phases: [RasterPhase]
  let prerenderedLayers: [PrerenderedLayer]
}

enum TilePlanner {
  static func buildPlan(
    width: Int,
    height: Int,
    origin: SIMD2<Float>,
    globals: GlobalsUniform,
    instances: [GPUInstance],
    resources: AtlasResources
  ) -> FramePlan {
    let fadeStops = SIMD2(globals.flags.z, globals.flags.w)
    let viewportRect = PixelRect(x0: 0, y0: 0, x1: width, y1: height)
    var phases: [RasterPhase] = []
    var currentOps: [TileOp] = []
    var prerendered: [PrerenderedLayer] = []
    var backdropCount = 0

    func flushPhase(backdropAfter: GPUInstance?) {
      phases.append(
        binPhase(width: width, height: height, ops: currentOps, backdropAfter: backdropAfter))
      currentOps.removeAll(keepingCapacity: true)
    }

    var idx = 0
    while idx < instances.count {
      let inst = instances[idx]
      let kind = decodeKind(inst)
      switch kind {
      case .layer:
        let endIdx = matchingLayerEnd(in: instances, startingAt: idx)
        let children = Array(instances[(idx + 1)..<endIdx])
        if inst.fill.w.isFinite && inst.fill.w > 0.0 && !children.isEmpty {
          let needsPrerender =
            inst.params.z > 0.05 || inst.border.y != 0.0
            || children.contains {
              decodeKind($0) == .backdropBlur
            }
          if needsPrerender {
            let (layerObj, destBounds) = prerenderLayer(
              begin: inst, children: children, parentOrigin: origin,
              viewportRect: viewportRect, globals: globals, resources: resources
            )
            if !destBounds.isEmpty {
              let id = prerendered.count
              prerendered.append(layerObj)
              let clip = ClipEvaluator(clip: inst.clip, fade: inst.fade, fadeStops: fadeStops)
              currentOps.append(.compositeLayer(layerIndex: id, clip: clip, bounds: destBounds))
            }
          } else {
            appendLocalLayerOps(
              begin: inst, children: children, origin: origin, viewportRect: viewportRect,
              fadeStops: fadeStops, globals: globals, resources: resources,
              into: &currentOps, prerendered: &prerendered
            )
          }
        }
        idx = endIdx + 1

      case .backdropBlur:
        let bounds = computeBounds(
          for: inst, kind: .backdropBlur, origin: origin, viewportRect: viewportRect)
        if !bounds.isEmpty && inst.fill.w > 0.0 {
          flushPhase(backdropAfter: inst)
          let id = backdropCount
          backdropCount += 1
          let clip = ClipEvaluator(clip: inst.clip, fade: inst.fade, fadeStops: fadeStops)
          currentOps.append(.compositeBackdrop(blurIndex: id, clip: clip, bounds: bounds))
        }
        idx += 1

      case .layerEnd, .effect:
        idx += 1

      default:
        let bounds = computeBounds(
          for: inst, kind: kind, origin: origin, viewportRect: viewportRect)
        if !bounds.isEmpty {
          let clip = ClipEvaluator(clip: inst.clip, fade: inst.fade, fadeStops: fadeStops)
          currentOps.append(.primitive(instance: inst, kind: kind, clip: clip, bounds: bounds))
        }
        idx += 1
      }
    }

    if !currentOps.isEmpty || phases.isEmpty {
      flushPhase(backdropAfter: nil)
    }
    return FramePlan(phases: phases, prerenderedLayers: prerendered)
  }

  private static func appendLocalLayerOps(
    begin: GPUInstance,
    children: [GPUInstance],
    origin: SIMD2<Float>,
    viewportRect: PixelRect,
    fadeStops: SIMD2<Float>,
    globals: GlobalsUniform,
    resources: AtlasResources,
    into ops: inout [TileOp],
    prerendered: inout [PrerenderedLayer]
  ) {
    let layerBounds = computeLayerBounds(
      begin: begin, children: children, origin: origin, viewportRect: viewportRect
    )
    guard !layerBounds.isEmpty else { return }
    let clip = ClipEvaluator(clip: begin.clip, fade: begin.fade, fadeStops: fadeStops)
    let additive = begin.params.x == 1.0
    ops.append(.openLocalLayer(begin: begin, clip: clip, additive: additive, bounds: layerBounds))

    var idx = 0
    while idx < children.count {
      let inst = children[idx]
      let kind = decodeKind(inst)
      if kind == .layer {
        let endIdx = matchingLayerEnd(in: children, startingAt: idx)
        let nested = Array(children[(idx + 1)..<endIdx])
        if inst.fill.w.isFinite && inst.fill.w > 0.0 && !nested.isEmpty {
          if inst.params.z > 0.05 || inst.border.y != 0.0 {
            let (layerObj, destBounds) = prerenderLayer(
              begin: inst, children: nested, parentOrigin: origin,
              viewportRect: layerBounds, globals: globals, resources: resources
            )
            let clippedDest = destBounds.intersected(with: layerBounds)
            if !clippedDest.isEmpty {
              let id = prerendered.count
              prerendered.append(layerObj)
              let nestedClip = ClipEvaluator(clip: inst.clip, fade: inst.fade, fadeStops: fadeStops)
              ops.append(.compositeLayer(layerIndex: id, clip: nestedClip, bounds: clippedDest))
            }
          } else {
            appendLocalLayerOps(
              begin: inst, children: nested, origin: origin, viewportRect: layerBounds,
              fadeStops: fadeStops, globals: globals, resources: resources,
              into: &ops, prerendered: &prerendered
            )
          }
        }
        idx = endIdx + 1
      } else if kind == .layerEnd || kind == .effect || kind == .backdropBlur {
        idx += 1
      } else {
        let b = computeBounds(for: inst, kind: kind, origin: origin, viewportRect: layerBounds)
        let clipped = b.intersected(with: layerBounds)
        if !clipped.isEmpty {
          let c = ClipEvaluator(clip: inst.clip, fade: inst.fade, fadeStops: fadeStops)
          ops.append(.primitive(instance: inst, kind: kind, clip: c, bounds: clipped))
        }
        idx += 1
      }
    }
    ops.append(.closeLocalLayer(begin: begin, clip: clip, additive: additive, bounds: layerBounds))
  }

  private static func prerenderLayer(
    begin: GPUInstance,
    children: [GPUInstance],
    parentOrigin: SIMD2<Float>,
    viewportRect: PixelRect,
    globals: GlobalsUniform,
    resources: AtlasResources
  ) -> (PrerenderedLayer, PixelRect) {
    let union = unionWorldBounds(begin: begin, children: children)
    let sigma = (begin.params.z.isFinite && begin.params.z > 0.0) ? min(begin.params.z, 256.0) : 0.0
    let pad = sigma > 0.05 ? (sigma * 3.0).rounded(.up) + 1.0 : 1.0
    if !union.x.isFinite || !union.y.isFinite || !union.z.isFinite || !union.w.isFinite
      || union.z <= union.x || union.w <= union.y
    {
      let empty = PrerenderedLayer(
        origin: .zero, buffer: LinearFramebuffer(width: 0, height: 0), begin: begin, additive: false
      )
      return (empty, PixelRect(x0: 0, y0: 0, x1: 0, y1: 0))
    }

    let ox = (union.x - pad).rounded(.down)
    let oy = (union.y - pad).rounded(.down)
    let targetW = UberSDF.clampedInt((union.z + pad).rounded(.up) - ox, min: 0, max: 4096)
    let targetH = UberSDF.clampedInt((union.w + pad).rounded(.up) - oy, min: 0, max: 4096)
    let layerOrigin = SIMD2(ox, oy)
    let additive = begin.params.x == 1.0

    var buffer = TiledRasterizer.renderLinear(
      width: targetW, height: targetH, origin: layerOrigin, additiveTarget: additive,
      globals: globals, instances: children, resources: resources
    )
    if sigma > 0.05 {
      buffer = buffer.gaussianBlur(sigma: sigma, saturateSource: additive)
    }

    let angle = begin.border.y.isFinite ? begin.border.y : 0.0
    let pivot = SIMD2(
      begin.border.z.isFinite ? begin.border.z : 0.0,
      begin.border.w.isFinite ? begin.border.w : 0.0
    )
    let destWorld = rotatedRectBounds(
      minX: ox, minY: oy, maxX: ox + Float(targetW), maxY: oy + Float(targetH),
      angle: angle, pivot: pivot
    )
    let destRect = clipAndConvert(
      world: destWorld, clip: begin.clip, origin: parentOrigin, viewport: viewportRect
    )
    let obj = PrerenderedLayer(
      origin: layerOrigin, buffer: buffer, begin: begin, additive: additive)
    return (obj, destRect)
  }

  private static func binPhase(
    width: Int,
    height: Int,
    ops: [TileOp],
    backdropAfter: GPUInstance?
  ) -> RasterPhase {
    let tw = TiledRasterizer.tileWidth
    let th = TiledRasterizer.tileHeight
    let cols = (width + tw - 1) / tw
    let rows = (height + th - 1) / th
    var tileOps = [[Int]](repeating: [], count: cols * rows)
    for (opIdx, op) in ops.enumerated() {
      let b = op.bounds
      if b.isEmpty { continue }
      let tx0 = max(b.x0 / tw, 0)
      let tx1 = min((b.x1 - 1) / tw, cols - 1)
      let ty0 = max(b.y0 / th, 0)
      let ty1 = min((b.y1 - 1) / th, rows - 1)
      if ty0 > ty1 || tx0 > tx1 { continue }
      for ty in ty0...ty1 {
        let rowStart = ty * cols
        for tx in tx0...tx1 {
          tileOps[rowStart + tx].append(opIdx)
        }
      }
    }
    return RasterPhase(
      tileCols: cols, tileRows: rows, tileOps: tileOps, ops: ops, backdropAfter: backdropAfter
    )
  }
}

extension TilePlanner {
  static func decodeKind(_ inst: GPUInstance) -> PrimitiveKind {
    guard inst.params.y.isFinite else { return .effect }
    let raw = UberSDF.clampedInt(inst.params.y + 0.5, min: 0, max: 255)
    return PrimitiveKind(rawValue: UInt8(raw)) ?? .effect
  }

  private static func matchingLayerEnd(in instances: [GPUInstance], startingAt start: Int) -> Int {
    var depth = 1
    var cursor = start + 1
    while cursor < instances.count {
      let k = decodeKind(instances[cursor])
      if k == .layer {
        depth += 1
      } else if k == .layerEnd {
        depth -= 1
        if depth == 0 { return cursor }
      }
      cursor += 1
    }
    return instances.count
  }

  private static func unionWorldBounds(begin: GPUInstance, children: [GPUInstance]) -> SIMD4<Float>
  {
    let hasValidRect =
      begin.rect.x.isFinite && begin.rect.y.isFinite
      && begin.rect.z.isFinite && begin.rect.w.isFinite
      && begin.rect.z > 0.0 && begin.rect.w > 0.0
    var minX = hasValidRect ? begin.rect.x : Float.greatestFiniteMagnitude
    var minY = hasValidRect ? begin.rect.y : Float.greatestFiniteMagnitude
    var maxX = hasValidRect ? (begin.rect.x + begin.rect.z) : -Float.greatestFiniteMagnitude
    var maxY = hasValidRect ? (begin.rect.y + begin.rect.w) : -Float.greatestFiniteMagnitude

    var idx = 0
    while idx < children.count {
      let child = children[idx]
      let kind = decodeKind(child)
      if kind == .layer {
        let endIdx = matchingLayerEnd(in: children, startingAt: idx)
        let nested = Array(children[(idx + 1)..<endIdx])
        if child.fill.w.isFinite && child.fill.w > 0.0 && !nested.isEmpty,
          let wb = layerWorldBounds(begin: child, children: nested)
        {
          minX = min(minX, wb.x)
          minY = min(minY, wb.y)
          maxX = max(maxX, wb.z)
          maxY = max(maxY, wb.w)
        }
        idx = endIdx + 1
      } else if kind == .layerEnd || kind == .effect {
        idx += 1
      } else {
        if let wb = worldBounds(for: child, kind: kind),
          let clipped = intersectClip(world: wb, clip: child.clip)
        {
          minX = min(minX, clipped.x)
          minY = min(minY, clipped.y)
          maxX = max(maxX, clipped.z)
          maxY = max(maxY, clipped.w)
        }
        idx += 1
      }
    }
    return SIMD4(minX, minY, maxX, maxY)
  }

  private static func layerWorldBounds(begin: GPUInstance, children: [GPUInstance]) -> SIMD4<Float>?
  {
    let u = unionWorldBounds(begin: begin, children: children)
    guard u.x.isFinite && u.y.isFinite && u.z.isFinite && u.w.isFinite,
      u.z > u.x && u.w > u.y
    else {
      return nil
    }
    let sigma = (begin.params.z.isFinite && begin.params.z > 0.0) ? min(begin.params.z, 256.0) : 0.0
    let angle = begin.border.y.isFinite ? begin.border.y : 0.0
    let world: SIMD4<Float>
    if sigma > 0.05 || angle != 0.0 {
      let pad = sigma > 0.05 ? (sigma * 3.0).rounded(.up) + 1.0 : 1.0
      let ox = (u.x - pad).rounded(.down)
      let oy = (u.y - pad).rounded(.down)
      let x1 = (u.z + pad).rounded(.up)
      let y1 = (u.w + pad).rounded(.up)
      let pivot = SIMD2(
        begin.border.z.isFinite ? begin.border.z : 0.0,
        begin.border.w.isFinite ? begin.border.w : 0.0
      )
      world = rotatedRectBounds(minX: ox, minY: oy, maxX: x1, maxY: y1, angle: angle, pivot: pivot)
    } else {
      world = u
    }
    return intersectClip(world: world, clip: begin.clip)
  }

  private static func intersectClip(world: SIMD4<Float>, clip: SIMD4<Float>) -> SIMD4<Float>? {
    guard world.x.isFinite && world.y.isFinite && world.z.isFinite && world.w.isFinite,
      clip.x.isFinite && clip.y.isFinite && clip.z.isFinite && clip.w.isFinite,
      clip.z > clip.x && clip.w > clip.y
    else {
      return nil
    }
    let minX = max(world.x, clip.x - 1.0)
    let minY = max(world.y, clip.y - 1.0)
    let maxX = min(world.z, clip.z + 1.0)
    let maxY = min(world.w, clip.w + 1.0)
    return (maxX > minX && maxY > minY) ? SIMD4(minX, minY, maxX, maxY) : nil
  }

  private static func computeLayerBounds(
    begin: GPUInstance,
    children: [GPUInstance],
    origin: SIMD2<Float>,
    viewportRect: PixelRect
  ) -> PixelRect {
    let u = unionWorldBounds(begin: begin, children: children)
    if !u.x.isFinite || !u.y.isFinite || !u.z.isFinite || !u.w.isFinite
      || u.z <= u.x || u.w <= u.y
    {
      return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    }
    return clipAndConvert(world: u, clip: begin.clip, origin: origin, viewport: viewportRect)
  }

  private static func computeBounds(
    for i: GPUInstance,
    kind: PrimitiveKind,
    origin: SIMD2<Float>,
    viewportRect: PixelRect
  ) -> PixelRect {
    guard let wb = worldBounds(for: i, kind: kind) else {
      return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    }
    return clipAndConvert(world: wb, clip: i.clip, origin: origin, viewport: viewportRect)
  }

  private static func clipAndConvert(
    world: SIMD4<Float>,
    clip: SIMD4<Float>,
    origin: SIMD2<Float>,
    viewport: PixelRect
  ) -> PixelRect {
    guard let clipped = intersectClip(world: world, clip: clip) else {
      return PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)
    }
    return PixelRect(
      x0: UberSDF.clampedInt(
        (clipped.x - origin.x).rounded(.down), min: viewport.x0, max: viewport.x1),
      y0: UberSDF.clampedInt(
        (clipped.y - origin.y).rounded(.down), min: viewport.y0, max: viewport.y1),
      x1: UberSDF.clampedInt(
        (clipped.z - origin.x).rounded(.up), min: viewport.x0, max: viewport.x1),
      y1: UberSDF.clampedInt(
        (clipped.w - origin.y).rounded(.up), min: viewport.y0, max: viewport.y1)
    )
  }

  private static func worldBounds(for i: GPUInstance, kind: PrimitiveKind) -> SIMD4<Float>? {
    switch kind {
    case .segment:
      guard i.params.x.isFinite && i.params.x > 0.0,
        i.radii.x.isFinite && i.radii.y.isFinite && i.radii.z.isFinite && i.radii.w.isFinite
      else {
        return nil
      }
      let pad = min(max(i.params.x, 0.5), 4096.0) + 1.5
      return SIMD4(
        min(i.radii.x, i.radii.z) - pad, min(i.radii.y, i.radii.w) - pad,
        max(i.radii.x, i.radii.z) + pad, max(i.radii.y, i.radii.w) + pad
      )
    case .triangle:
      let area2 =
        (i.radii.z - i.radii.x) * (i.uv.y - i.radii.y)
        - (i.radii.w - i.radii.y) * (i.uv.x - i.radii.x)
      guard area2.isFinite && abs(area2) > 1e-6 else { return nil }
      let pad: Float = 1.5
      return SIMD4(
        min(min(i.radii.x, i.radii.z), i.uv.x) - pad,
        min(min(i.radii.y, i.radii.w), i.uv.y) - pad,
        max(max(i.radii.x, i.radii.z), i.uv.x) + pad,
        max(max(i.radii.y, i.radii.w), i.uv.y) + pad
      )
    case .shadow:
      guard validRect(i.rect) && i.params.z.isFinite else { return nil }
      let sigma = min(max(i.params.z, 0.0), 512.0)
      let g = sigma * 3.0 + 1.0
      return SIMD4(i.rect.x - g, i.rect.y - g, i.rect.x + i.rect.z + g, i.rect.y + i.rect.w + g)
    case .glyph:
      guard validRect(i.rect) else { return nil }
      let turn = i.params.x.isFinite ? i.params.x : 0.0
      if turn != 0.0 {
        let c = SIMD2(i.rect.x + i.rect.z * 0.5, i.rect.y + i.rect.w * 0.5)
        let rb = rotatedRectBounds(
          minX: i.rect.x, minY: i.rect.y, maxX: i.rect.x + i.rect.z, maxY: i.rect.y + i.rect.w,
          angle: turn, pivot: c
        )
        return SIMD4(rb.x - 1.0, rb.y - 1.0, rb.z + 1.0, rb.w + 1.0)
      }
      let g: Float = i.radii.w > 0.0 ? 1.0 : 0.0
      return SIMD4(i.rect.x - g, i.rect.y - g, i.rect.x + i.rect.z + g, i.rect.y + i.rect.w + g)
    case .insetShadow, .image, .backdropBlur:
      guard validRect(i.rect) else { return nil }
      return SIMD4(
        i.rect.x - 1.0, i.rect.y - 1.0, i.rect.x + i.rect.z + 1.0, i.rect.y + i.rect.w + 1.0)
    case .rect, .verticalGradient, .dashedBorder, .radialGradient:
      guard validRect(i.rect) else { return nil }
      let soft = i.params.z.isFinite ? min(max(i.params.z, 0.0), 512.0) : 0.0
      let g = 1.0 + soft * 2.0
      return SIMD4(i.rect.x - g, i.rect.y - g, i.rect.x + i.rect.z + g, i.rect.y + i.rect.w + g)
    case .layer, .layerEnd, .effect:
      return nil
    }
  }

  private static func validRect(_ rect: SIMD4<Float>) -> Bool {
    rect.x.isFinite && rect.y.isFinite && rect.z.isFinite && rect.w.isFinite
      && rect.z > 0.0 && rect.w > 0.0
  }

  private static func rotatedRectBounds(
    minX: Float,
    minY: Float,
    maxX: Float,
    maxY: Float,
    angle: Float,
    pivot: SIMD2<Float>
  ) -> SIMD4<Float> {
    if angle == 0.0 { return SIMD4(minX, minY, maxX, maxY) }
    let c = cosf(angle)
    let s = sinf(angle)
    let xs = [minX, maxX, maxX, minX]
    let ys = [minY, minY, maxY, maxY]
    var loX = Float.greatestFiniteMagnitude
    var loY = Float.greatestFiniteMagnitude
    var hiX = -Float.greatestFiniteMagnitude
    var hiY = -Float.greatestFiniteMagnitude
    for k in 0..<4 {
      let qx = xs[k] - pivot.x
      let qy = ys[k] - pivot.y
      let rx = pivot.x + c * qx - s * qy
      let ry = pivot.y + s * qx + c * qy
      loX = min(loX, rx)
      loY = min(loY, ry)
      hiX = max(hiX, rx)
      hiY = max(hiY, ry)
    }
    return SIMD4(loX - 1.0, loY - 1.0, hiX + 1.0, hiY + 1.0)
  }
}
