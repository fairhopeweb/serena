package import SerenaCore

/// Cache identity `(nodeID, signature)` attached to a retained `.layer` scope (`El::cache`).
package struct LayerCacheKey: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var nodeID: UInt64
  package var signature: UInt64

  package init(nodeID: UInt64, signature: UInt64) {
    self.nodeID = nodeID
    self.signature = signature
  }
}

/// Decision made once per balanced `Layer` / `LayerEnd` scope for a frame.
package enum LayerDisposition: Sendable, Equatable {
  /// Transparent, empty, unbalanced, or inside a `.skip`/`.cached` ancestor.
  case skip
  /// Drawn directly into its parent pass without acquiring an offscreen target.
  case inline
  /// Drawn into an isolated `Rgba16Float` target, then composited into its parent.
  case render(rect: SIMD4<Float>, targetID: UInt64, cache: LayerCacheKey?)
  /// Composited directly from a retained `Rgba16Float` cache target without redrawing children.
  case cached(rect: SIMD4<Float>, targetID: UInt64, cache: LayerCacheKey?)

  package var isRender: Bool {
    if case .render = self { return true }
    return false
  }

  package var isCached: Bool {
    if case .cached = self { return true }
    return false
  }

  package var targetRect: SIMD4<Float> {
    switch self {
    case .render(let rect, _, _), .cached(let rect, _, _):
      return rect
    case .skip, .inline:
      return .zero
    }
  }

  package var targetID: UInt64? {
    switch self {
    case .render(_, let id, _), .cached(_, let id, _):
      return id
    case .skip, .inline:
      return nil
    }
  }
}

/// Mid-pass split trigger inside an instance stream.
package enum PassSplitKind: UInt8, BitwiseCopyable, Sendable, Equatable {
  case backdropBlur = 0
  case effect = 1
}

/// Recorded mid-pass split marker for `BackdropBlur` or `Effect` slots.
package struct PassSplitMarker: BitwiseCopyable, Sendable, Equatable {
  package let instanceIndex: Int
  package let kind: PassSplitKind
  package let enclosingLayerIndex: Int?

  package init(instanceIndex: Int, kind: PassSplitKind, enclosingLayerIndex: Int?) {
    self.instanceIndex = instanceIndex
    self.kind = kind
    self.enclosingLayerIndex = enclosingLayerIndex
  }
}

/// Pooled offscreen `Rgba16Float` layer target descriptor (8 bytes per pixel).
package struct LayerTargetDescriptor: BitwiseCopyable, Sendable, Equatable {
  package let id: UInt64
  package let width: Int
  package let height: Int
  package let bytes: UInt64
  package var cacheKey: LayerCacheKey?
  /// Pixel coverage of the planned content, independent of the bucket capacity.
  var contentSize: SIMD2<Int> = .zero
  package var lastUsedFrame: UInt64
  package var hasBlurScratch: Bool

  package init(
    id: UInt64,
    width: Int,
    height: Int,
    cacheKey: LayerCacheKey? = nil,
    lastUsedFrame: UInt64 = 0,
    hasBlurScratch: Bool = false
  ) {
    self.id = id
    self.width = width
    self.height = height
    self.bytes = UInt64(max(width, 0)) * UInt64(max(height, 0)) * LayerPlanner.rgba16FloatBPP
    self.cacheKey = cacheKey
    self.lastUsedFrame = lastUsedFrame
    self.hasBlurScratch = hasBlurScratch
  }
}

/// Resolved scope metadata for one `Layer` / `LayerEnd` pair in a planned frame.
package struct PlannedLayerScope: Sendable, Equatable {
  package let index: Int
  package let beginIndex: Int
  package let endIndex: Int
  package let parentIndex: Int?
  package let depth: Int
  package let disposition: LayerDisposition
  package let blurSigma: Float
  package let isAdditive: Bool
  package let isDstIn: Bool
  package let isTurned: Bool
  package let isScaled: Bool

  package var isCached: Bool { disposition.isCached }

  package init(
    index: Int,
    beginIndex: Int,
    endIndex: Int,
    parentIndex: Int?,
    depth: Int,
    disposition: LayerDisposition,
    blurSigma: Float,
    isAdditive: Bool,
    isDstIn: Bool = false,
    isTurned: Bool,
    isScaled: Bool = false
  ) {
    self.index = index
    self.beginIndex = beginIndex
    self.endIndex = endIndex
    self.parentIndex = parentIndex
    self.depth = depth
    self.disposition = disposition
    self.blurSigma = blurSigma
    self.isAdditive = isAdditive
    self.isDstIn = isDstIn
    self.isTurned = isTurned
    self.isScaled = isScaled
  }
}

/// Complete layer planning output for one frame.
package struct LayerFramePlan: Sendable, Equatable {
  package let scopes: [PlannedLayerScope]
  package let splits: [PassSplitMarker]
  package let hasUnbalancedScopes: Bool
  package let hasIsolatedLayers: Bool
  package let hasTurnedLayers: Bool
  package let hasBlurOrEffect: Bool
  package let activeTargetCount: Int
  package let retainedBytes: UInt64
  package let spareBytes: UInt64
  package let targetAllocationsThisFrame: UInt64

  package init(
    scopes: [PlannedLayerScope],
    splits: [PassSplitMarker] = [],
    hasUnbalancedScopes: Bool = false,
    hasIsolatedLayers: Bool = false,
    hasTurnedLayers: Bool = false,
    hasBlurOrEffect: Bool = false,
    activeTargetCount: Int = 0,
    retainedBytes: UInt64 = 0,
    spareBytes: UInt64 = 0,
    targetAllocationsThisFrame: UInt64 = 0
  ) {
    self.scopes = scopes
    self.splits = splits
    self.hasUnbalancedScopes = hasUnbalancedScopes
    self.hasIsolatedLayers = hasIsolatedLayers
    self.hasTurnedLayers = hasTurnedLayers
    self.hasBlurOrEffect = hasBlurOrEffect
    self.activeTargetCount = activeTargetCount
    self.retainedBytes = retainedBytes
    self.spareBytes = spareBytes
    self.targetAllocationsThisFrame = targetAllocationsThisFrame
  }

  package static let empty = Self(
    scopes: [],
    splits: [],
    hasUnbalancedScopes: false,
    hasIsolatedLayers: false,
    hasTurnedLayers: false,
    hasBlurOrEffect: false,
    activeTargetCount: 0,
    retainedBytes: 0,
    spareBytes: 0,
    targetAllocationsThisFrame: 0
  )
}

struct ParsedLayerScope {
  let beginIndex: Int
  var endIndex: Int
  let parentIndex: Int?
  let depth: Int
  var edges: SIMD4<Float>
  let clip: SIMD4<Float>
  let fade: SIMD4<UInt32>
  let opacity: Float
  let isAdditive: Bool
  let isDstIn: Bool
  let blurSigma: Float
  let isTurned: Bool
  let isScaled: Bool
  let hasHole: Bool
  var hasDstInChild: Bool
  let beginInstance: GPUInstance
  let cacheKey: LayerCacheKey?
  var hidden: Bool
}

extension GPUInstance {
  /// Encodes a `PrimitiveKind.layer` scope-begin instance for `LayerPlanner` and `SerenaRef`.
  package static func layerBegin(
    rect: SIMD4<Float> = .zero,
    opacity: Float = 1.0,
    blurSigma: Float = 0.0,
    isAdditive: Bool = false,
    isDstIn: Bool = false,
    rotation: Float = 0.0,
    pivot: SIMD2<Float> = .zero,
    scale: SIMD2<Float> = SIMD2(1.0, 1.0),
    scalePivot: SIMD2<Float> = .zero,
    clip: SIMD4<Float> = GPUInstance.noClip,
    fade: SIMD4<UInt32> = .zero,
    cutoutHole: SIMD4<Float> = .zero,
    cacheKey: LayerCacheKey? = nil
  ) -> GPUInstance {
    let uv: SIMD4<Float>
    let cacheFlag: Float
    if let key = cacheKey {
      uv = SIMD4(
        Float(bitPattern: UInt32(truncatingIfNeeded: key.nodeID)),
        Float(bitPattern: UInt32(truncatingIfNeeded: key.nodeID >> 32)),
        Float(bitPattern: UInt32(truncatingIfNeeded: key.signature)),
        Float(bitPattern: UInt32(truncatingIfNeeded: key.signature >> 32))
      )
      cacheFlag = 1.0
    } else {
      let sx = scale.x.isFinite ? scale.x : 1.0
      let sy = scale.y.isFinite ? scale.y : 1.0
      if abs(sx - 1.0) > 1e-5 || abs(sy - 1.0) > 1e-5 {
        let px = scalePivot.x.isFinite ? scalePivot.x : 0.0
        let py = scalePivot.y.isFinite ? scalePivot.y : 0.0
        uv = SIMD4(px, py, sx, sy)
      } else {
        uv = .zero
      }
      cacheFlag = 0.0
    }
    let blendFlag: Float = isDstIn ? 2.0 : (isAdditive ? 1.0 : 0.0)
    return GPUInstance(
      rect: rect,
      radii: cacheKey == nil ? cutoutHole : .zero,
      fill: SIMD4(0.0, 0.0, 0.0, opacity),
      border: SIMD4(0.0, rotation, pivot.x, pivot.y),
      params: SIMD4(blendFlag, PrimitiveKind.layer.shaderValue, blurSigma, cacheFlag),
      uv: uv,
      clip: clip,
      fade: fade
    )
  }

  /// Encodes a balanced `PrimitiveKind.layerEnd` scope sentinel.
  package static func layerEnd() -> GPUInstance {
    GPUInstance(
      rect: .zero,
      params: SIMD4(0.0, PrimitiveKind.layerEnd.shaderValue, 0.0, 0.0)
    )
  }

  /// Encodes a `PrimitiveKind.backdropBlur` split record.
  package static func backdropBlur(
    rect: SIMD4<Float>,
    radii: SIMD4<Float> = .zero,
    sigma: Float,
    opacity: Float = 1.0,
    clip: SIMD4<Float> = GPUInstance.noClip,
    fade: SIMD4<UInt32> = .zero
  ) -> GPUInstance {
    GPUInstance(
      rect: rect,
      radii: radii,
      fill: SIMD4(0.0, 0.0, 0.0, opacity),
      params: SIMD4(sigma, PrimitiveKind.backdropBlur.shaderValue, 0.0, 1.0),
      clip: clip,
      fade: fade
    )
  }

  /// Encodes a `PrimitiveKind.image` textured quad instance in atlas texel coordinates.
  package static func image(
    rect: SIMD4<Float>,
    uv: SIMD4<Float>,
    pageIndex: Int,
    radii: SIMD4<Float> = .zero,
    opacity: Float = 1.0,
    tint: Color? = nil,
    nearest: Bool = false,
    premultiplied: Bool = false,
    clip: SIMD4<Float> = Self.noClip,
    fade: SIMD4<UInt32> = .zero
  ) -> Self {
    let safeOpacity = opacity.isFinite ? min(max(opacity, 0.0), 1.0) : 1.0
    var flags: UInt32 = 0
    if premultiplied {
      flags |= 1
    }
    let fill: SIMD4<Float>
    if let tint {
      flags |= 2
      fill = tint.scaledOpacity(by: safeOpacity).simd
    } else {
      fill = SIMD4(1.0, 1.0, 1.0, safeOpacity)
    }
    if nearest {
      flags |= 4
    }
    return Self(
      rect: rect,
      radii: radii,
      fill: fill,
      border: .zero,
      params: SIMD4(
        Float(pageIndex),
        PrimitiveKind.image.shaderValue,
        Float(flags),
        0.0
      ),
      uv: uv,
      clip: clip,
      fade: fade
    )
  }

  /// Encodes a `PrimitiveKind.effect` compositor split slot.
  package static func effectSlot(
    rect: SIMD4<Float>,
    needsBackdrop: Bool = false,
    clip: SIMD4<Float> = GPUInstance.noClip
  ) -> GPUInstance {
    GPUInstance(
      rect: rect,
      fill: SIMD4(0.0, 0.0, 0.0, 1.0),
      params: SIMD4(needsBackdrop ? 1.0 : 0.0, PrimitiveKind.effect.shaderValue, 0.0, 1.0),
      clip: clip
    )
  }
}
