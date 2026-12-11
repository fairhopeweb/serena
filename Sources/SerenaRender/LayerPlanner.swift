/// Balanced `Layer`/`LayerEnd` scope planner managing pooled `Rgba16Float` targets across
/// `active`, `retained` (64 MiB LRU cache budget), and `spare` (32 MiB spare pool).
package struct LayerPlanner: ~Copyable {
  package static let rgba16FloatBPP: UInt64 = 8
  package static let defaultCacheBudgetBytes: UInt64 = 64 * 1024 * 1024
  package static let defaultSpareBudgetBytes: UInt64 = 32 * 1024 * 1024
  package static let bucketSize = 64
  package static let maxCacheDimension = 4096
  package static let defaultMaxTargetDimension = 8192

  package let cacheBudgetBytes: UInt64
  package let spareBudgetBytes: UInt64
  package let maxCacheDimension: Int
  package let maxTargetDimension: Int

  package private(set) var active: [LayerTargetDescriptor?]
  package private(set) var retained: [LayerTargetDescriptor]
  package private(set) var spare: [LayerTargetDescriptor]
  package private(set) var totalTargetAllocations: UInt64
  package private(set) var frameStamp: UInt64
  private var nextTargetID: UInt64

  package init(
    cacheBudgetBytes: UInt64 = LayerPlanner.defaultCacheBudgetBytes,
    spareBudgetBytes: UInt64 = LayerPlanner.defaultSpareBudgetBytes,
    maxCacheDimension: Int = LayerPlanner.maxCacheDimension,
    maxTargetDimension: Int = LayerPlanner.defaultMaxTargetDimension
  ) {
    self.cacheBudgetBytes = cacheBudgetBytes
    self.spareBudgetBytes = spareBudgetBytes
    self.maxCacheDimension = maxCacheDimension
    self.maxTargetDimension = maxTargetDimension
    self.active = []
    self.retained = []
    self.spare = []
    self.totalTargetAllocations = 0
    self.frameStamp = 0
    self.nextTargetID = 1
  }

  package var retainedBytes: UInt64 {
    retained.reduce(0) { $0 + $1.bytes }
  }

  package var spareBytes: UInt64 {
    spare.reduce(0) { $0 + $1.bytes }
  }

  /// Whether a layer clip can use hardware scissor without isolating into an offscreen target.
  package static func isScissorClip(_ clip: SIMD4<Float>, fade: SIMD4<UInt32>) -> Bool {
    if clip == GPUInstance.noClip { return true }
    guard fade == .zero else { return false }
    return abs(clip.x - clip.x.rounded()) < 1e-3
      && abs(clip.y - clip.y.rounded()) < 1e-3
      && abs(clip.z - clip.z.rounded()) < 1e-3
      && abs(clip.w - clip.w.rounded()) < 1e-3
  }

  /// Rounds `(width, height)` up to whole 64-pixel target buckets.
  package static func bucketDimensions(width: Int, height: Int) -> (width: Int, height: Int) {
    let bw = ((max(width, 0) + bucketSize - 1) / bucketSize) * bucketSize
    let bh = ((max(height, 0) + bucketSize - 1) / bucketSize) * bucketSize
    return (bw, bh)
  }

  /// Returns `true` when `target` fits `(width, height)` without exceeding 2x bucketed area.
  package static func sizeFits(
    targetWidth: Int,
    targetHeight: Int,
    width: Int,
    height: Int
  ) -> Bool {
    guard targetWidth >= width && targetHeight >= height else { return false }
    let bucket = bucketDimensions(width: width, height: height)
    if targetWidth == bucket.width && targetHeight == bucket.height { return true }
    let targetArea = UInt64(targetWidth) * UInt64(targetHeight)
    let floorArea = UInt64(max(width, bucketSize)) * UInt64(max(height, bucketSize))
    return targetArea <= 2 * floorArea
  }

  /// Releases all active, retained, and spare target descriptors.
  package mutating func reset() {
    active.removeAll()
    retained.removeAll()
    spare.removeAll()
  }

  /// Plans layer scopes, dispositions, pass splits, and target pool transitions for one frame.
  package mutating func plan(
    instances: Span<GPUInstance>,
    viewport: SIMD2<Float>,
    isolate: Bool = true,
    isTargetRendered: (UInt64, SIMD2<Int>) -> Bool = { _, _ in true }
  ) -> LayerFramePlan {
    frameStamp &+= 1
    let allocationsBefore = totalTargetAllocations
    let parsed = parseScopes(instances: instances)

    var reusableSlots = active
    for idx in reusableSlots.indices {
      if let target = reusableSlots[idx], target.cacheKey != nil {
        retained.append(target)
        reusableSlots[idx] = nil
      }
    }

    var dispositions = [LayerDisposition](repeating: .skip, count: parsed.scopes.count)
    var nextActive = [LayerTargetDescriptor?](repeating: nil, count: parsed.scopes.count)
    var activeCacheBytes: UInt64 = 0

    claimCachedHits(
      instances: instances,
      parsed: parsed.scopes,
      isTargetRendered: isTargetRendered,
      isolate: isolate,
      dispositions: &dispositions,
      nextActive: &nextActive,
      activeCacheBytes: &activeCacheBytes
    )
    assignRemainingScopes(
      instances: instances,
      parsed: parsed.scopes,
      viewport: viewport,
      isolate: isolate,
      reusableSlots: &reusableSlots,
      dispositions: &dispositions,
      nextActive: &nextActive,
      activeCacheBytes: &activeCacheBytes
    )

    for idx in reusableSlots.indices {
      if let unused = reusableSlots[idx] {
        parkIntoSpare(unused)
      }
    }
    trimRetained(activeCacheBytes: activeCacheBytes)
    active = nextActive

    return buildFramePlan(
      parsed: parsed.scopes,
      splits: parsed.splits,
      hasUnbalanced: parsed.hasUnbalanced,
      dispositions: dispositions,
      allocationsThisFrame: totalTargetAllocations - allocationsBefore
    )
  }

  private mutating func claimCachedHits(
    instances: Span<GPUInstance>,
    parsed: [ParsedLayerScope],
    isTargetRendered: (UInt64, SIMD2<Int>) -> Bool,
    isolate: Bool,
    dispositions: inout [LayerDisposition],
    nextActive: inout [LayerTargetDescriptor?],
    activeCacheBytes: inout UInt64
  ) {
    guard isolate else { return }
    for idx in parsed.indices {
      let scope = parsed[idx]
      guard !scope.hidden, !scope.isDstIn, scope.opacity > 0.0, let key = scope.cacheKey,
        !hasIneligibleAncestor(of: scope, parsed: parsed, dispositions: dispositions)
      else {
        continue
      }
      let rect = Self.rectFromEdges(scope.edges)
      guard rect.z > 0 && rect.w > 0 else { continue }
      let size = cachePixelSize(scope, rect: rect, instances: instances)
      // A cached parent suppresses every child pass. The bucket alone cannot prove coverage.
      guard
        let retIdx = retained.firstIndex(where: { $0.cacheKey == key && $0.contentSize == size }),
        isTargetRendered(retained[retIdx].id, size)
      else { continue }
      let bytes = retained[retIdx].bytes
      let overBudget = activeCacheBytes + bytes > cacheBudgetBytes
      if overBudget && scope.beginIndex + 1 < scope.endIndex { continue }
      var target = retained.remove(at: retIdx)
      target.lastUsedFrame = frameStamp
      if !overBudget { activeCacheBytes += bytes }
      let keptKey: LayerCacheKey? = overBudget ? nil : key
      target.cacheKey = keptKey
      nextActive[idx] = target
      dispositions[idx] = .cached(rect: rect, targetID: target.id, cache: keptKey)
    }
  }
}

extension LayerPlanner {
  private func cachePixelSize(
    _ scope: ParsedLayerScope, rect: SIMD4<Float>, instances: Span<GPUInstance>
  ) -> SIMD2<Int> {
    let pixels = Self.layerPixelRect(
      rect, begin: scope.beginIndex, end: scope.endIndex,
      sigma: scope.blurSigma, transformed: scope.isTurned || scope.isScaled,
      instances: instances, maxDim: maxTargetDimension + 1
    )
    return SIMD2(Int(pixels.z), Int(pixels.w))
  }

  private func hasIneligibleAncestor(
    of scope: ParsedLayerScope,
    parsed: [ParsedLayerScope],
    dispositions: [LayerDisposition]
  ) -> Bool {
    var parent = scope.parentIndex
    while let p = parent {
      if parsed[p].hidden || parsed[p].opacity <= 0.0 { return true }
      if case .cached = dispositions[p] { return true }
      parent = parsed[p].parentIndex
    }
    return false
  }

  private func hasUnclippedAncestor(
    of scope: ParsedLayerScope,
    parsed: [ParsedLayerScope]
  ) -> Bool {
    var parent = scope.parentIndex
    while let p = parent {
      let parentScope = parsed[p]
      if parentScope.cacheKey != nil || parentScope.isTurned || parentScope.isScaled
        || parentScope.blurSigma > 0.05
      {
        return true
      }
      parent = parsed[p].parentIndex
    }
    return false
  }

  private mutating func assignRemainingScopes(
    instances: Span<GPUInstance>,
    parsed: [ParsedLayerScope],
    viewport: SIMD2<Float>,
    isolate: Bool,
    reusableSlots: inout [LayerTargetDescriptor?],
    dispositions: inout [LayerDisposition],
    nextActive: inout [LayerTargetDescriptor?],
    activeCacheBytes: inout UInt64
  ) {
    for idx in parsed.indices {
      if case .cached = dispositions[idx] { continue }
      let scope = parsed[idx]
      let parentDisp = scope.parentIndex.map { dispositions[$0] }
      let parentAdditive = scope.parentIndex.map { parsed[$0].isAdditive } ?? false
      let preserveParentBounds = hasUnclippedAncestor(of: scope, parsed: parsed)
      let verdict = resolveScopeDisposition(
        instances: instances,
        scope: scope,
        parentDisp: parentDisp,
        parentAdditive: parentAdditive,
        preserveParentBounds: preserveParentBounds,
        viewport: viewport,
        isolate: isolate,
        slotIndex: idx,
        reusableSlots: &reusableSlots,
        activeCacheBytes: &activeCacheBytes
      )
      dispositions[idx] = verdict.disposition
      nextActive[idx] = verdict.target
    }
  }

  private mutating func resolveScopeDisposition(
    instances: Span<GPUInstance>,
    scope: ParsedLayerScope,
    parentDisp: LayerDisposition?,
    parentAdditive: Bool,
    preserveParentBounds: Bool,
    viewport: SIMD2<Float>,
    isolate: Bool,
    slotIndex: Int,
    reusableSlots: inout [LayerTargetDescriptor?],
    activeCacheBytes: inout UInt64
  ) -> (disposition: LayerDisposition, target: LayerTargetDescriptor?) {
    let rect = Self.rectFromEdges(scope.edges)
    if scope.hidden || isCoveredByParent(parentDisp) {
      return (.skip, nil)
    }
    if !scope.isDstIn && (scope.opacity <= 0.0 || rect.z <= 0.0 || rect.w <= 0.0) {
      return (.skip, nil)
    }
    if !isolate { return (.inline, nil) }
    let wantsIsolation =
      scope.cacheKey != nil || scope.opacity < 1.0 || scope.isAdditive || scope.isDstIn
      || scope.hasDstInChild || parentAdditive
      || scope.blurSigma > 0.05 || scope.fade.w != 0
      || !Self.isScissorClip(scope.clip, fade: scope.fade) || scope.isTurned || scope.isScaled
      || scope.hasHole
    if !wantsIsolation { return (.inline, nil) }

    let preserveUnclipped =
      scope.cacheKey != nil || scope.isTurned || scope.isScaled || scope.blurSigma > 0.05
      || preserveParentBounds
    var bounds = clampedTargetRect(rect, viewport: viewport, hasCache: preserveUnclipped)
    var width = clampedInt(bounds.z.rounded(.up), min: 0, max: maxTargetDimension + 1)
    var height = clampedInt(bounds.w.rounded(.up), min: 0, max: maxTargetDimension + 1)
    if width <= 0 || height <= 0 {
      guard scope.isDstIn else { return (.skip, nil) }
      bounds = SIMD4(0.0, 0.0, 1.0, 1.0)
      width = 1
      height = 1
    }
    if scope.cacheKey != nil {
      let size = cachePixelSize(scope, rect: bounds, instances: instances)
      width = size.x
      height = size.y
    }
    let bucket = Self.bucketDimensions(width: width, height: height)
    guard bucket.width <= maxTargetDimension && bucket.height <= maxTargetDimension else {
      return (.inline, nil)
    }
    let bucketBytes = UInt64(bucket.width) * UInt64(bucket.height) * Self.rgba16FloatBPP
    var assignedCache: LayerCacheKey?
    if let key = scope.cacheKey {
      if bucket.width <= maxCacheDimension && bucket.height <= maxCacheDimension
        && activeCacheBytes + bucketBytes <= cacheBudgetBytes
      {
        activeCacheBytes += bucketBytes
        assignedCache = key
      } else {
        dropRetained(nodeID: key.nodeID)
      }
    }
    var target = acquireTarget(
      slotIndex: slotIndex, width: width, height: height, bucket: bucket,
      cacheKey: assignedCache, needsBlur: scope.blurSigma > 0.05, reusableSlots: &reusableSlots
    )
    target.contentSize = SIMD2(width, height)
    return (.render(rect: bounds, targetID: target.id, cache: assignedCache), target)
  }

  private mutating func acquireTarget(
    slotIndex: Int,
    width: Int,
    height: Int,
    bucket: (width: Int, height: Int),
    cacheKey: LayerCacheKey?,
    needsBlur: Bool,
    reusableSlots: inout [LayerTargetDescriptor?]
  ) -> LayerTargetDescriptor {
    if let key = cacheKey,
      let oldIdx = retained.firstIndex(where: { $0.cacheKey?.nodeID == key.nodeID })
    {
      var prev = retained.remove(at: oldIdx)
      if Self.sizeFits(
        targetWidth: prev.width, targetHeight: prev.height, width: width, height: height)
      {
        prev.cacheKey = key
        prev.lastUsedFrame = frameStamp
        prev.hasBlurScratch = needsBlur
        return prev
      }
      parkIntoSpare(prev)
    }
    if slotIndex < reusableSlots.count, var existing = reusableSlots[slotIndex],
      Self.sizeFits(
        targetWidth: existing.width, targetHeight: existing.height, width: width, height: height)
    {
      reusableSlots[slotIndex] = nil
      existing.cacheKey = cacheKey
      existing.lastUsedFrame = frameStamp
      existing.hasBlurScratch = needsBlur
      return existing
    }
    if let spareIdx = spare.firstIndex(where: {
      Self.sizeFits(targetWidth: $0.width, targetHeight: $0.height, width: width, height: height)
    }) {
      var reused = spare.remove(at: spareIdx)
      reused.cacheKey = cacheKey
      reused.lastUsedFrame = frameStamp
      reused.hasBlurScratch = needsBlur
      return reused
    }
    let created = LayerTargetDescriptor(
      id: nextTargetID, width: bucket.width, height: bucket.height,
      cacheKey: cacheKey, lastUsedFrame: frameStamp, hasBlurScratch: needsBlur
    )
    nextTargetID &+= 1
    totalTargetAllocations &+= 1
    return created
  }

  private mutating func parkIntoSpare(_ target: LayerTargetDescriptor) {
    var parked = target
    parked.cacheKey = nil
    parked.hasBlurScratch = false
    guard parked.bytes <= spareBudgetBytes else { return }
    spare.append(parked)
    while spareBytes > spareBudgetBytes, !spare.isEmpty {
      spare.remove(at: oldestIndex(in: spare))
    }
  }

  private mutating func trimRetained(activeCacheBytes: UInt64) {
    let available = cacheBudgetBytes > activeCacheBytes ? (cacheBudgetBytes - activeCacheBytes) : 0
    while retainedBytes > available, !retained.isEmpty {
      retained.remove(at: oldestIndex(in: retained))
    }
  }

  private mutating func dropRetained(nodeID: UInt64) {
    if let idx = retained.firstIndex(where: { $0.cacheKey?.nodeID == nodeID }) {
      retained.remove(at: idx)
    }
  }
}
