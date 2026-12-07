import SerenaRef

#if canImport(CSerenaMetal)
  internal import CSerenaMetal
#endif

// MARK: - Glyph & Image Atlas Management

extension MetalResourcePool {
  var glyphPageCount: Int { glyphTextures.count }
  var imageCount: Int { imageTextures.count }

  func uploadGlyphPage(_ page: GlyphPage) throws(MetalError) {
    let maxDim = context.adapterInfo.maxTextureDimension2D
    guard page.width > 0 && page.height > 0 && page.width <= maxDim && page.height <= maxDim else {
      glyphTextures.append(dummyGlyphTexture)
      return
    }
    try Self.validateGlyphPage(page)
    let tex = try MetalOwnedTexture(
      context: context,
      width: page.width,
      height: page.height,
      format: .r8Unorm,
      usage: [.shaderRead],
      shared: true
    )
    try tex.upload(
      width: page.width, height: page.height, bytes: page.bytes, bytesPerRow: page.width)
    glyphTextures.append(tex)
  }

  func replaceGlyphPage(at index: Int, _ page: GlyphPage) throws(MetalError) {
    guard index >= 0 && index < glyphTextures.count else { return }
    let maxDim = context.adapterInfo.maxTextureDimension2D
    guard page.width > 0 && page.height > 0 && page.width <= maxDim && page.height <= maxDim else {
      glyphTextures[index] = dummyGlyphTexture
      return
    }
    try Self.validateGlyphPage(page)
    let created = try MetalOwnedTexture(
      context: context,
      width: page.width,
      height: page.height,
      format: .r8Unorm,
      usage: [.shaderRead],
      shared: true
    )
    try created.upload(
      width: page.width, height: page.height, bytes: page.bytes, bytesPerRow: page.width)
    glyphTextures[index] = created
  }

  func appendDummyGlyphPage() {
    glyphTextures.append(dummyGlyphTexture)
  }

  func setDummyGlyphPage(at index: Int) {
    guard index >= 0 && index < glyphTextures.count else { return }
    glyphTextures[index] = dummyGlyphTexture
  }

  func truncateGlyphPages(to count: Int) {
    let clamped = max(count, 0)
    if clamped < glyphTextures.count {
      glyphTextures.removeSubrange(clamped..<glyphTextures.count)
    }
  }

  func uploadImage(_ image: RGBA8Framebuffer) throws(MetalError) {
    let maxDim = context.adapterInfo.maxTextureDimension2D
    guard image.width > 0 && image.height > 0 && image.width <= maxDim && image.height <= maxDim
    else {
      imageTextures.append(dummyImageTexture)
      return
    }
    try Self.validateImage(image)
    let tex = try MetalOwnedTexture(
      context: context,
      width: image.width,
      height: image.height,
      format: .rgba8UnormSRGB,
      usage: [.shaderRead],
      shared: true
    )
    try tex.upload(
      width: image.width, height: image.height, bytes: image.bytes, bytesPerRow: image.width * 4)
    imageTextures.append(tex)
  }

  func replaceImage(at index: Int, _ image: RGBA8Framebuffer) throws(MetalError) {
    guard index >= 0 && index < imageTextures.count else { return }
    let maxDim = context.adapterInfo.maxTextureDimension2D
    guard image.width > 0 && image.height > 0 && image.width <= maxDim && image.height <= maxDim
    else {
      imageTextures[index] = dummyImageTexture
      return
    }
    try Self.validateImage(image)
    let created = try MetalOwnedTexture(
      context: context,
      width: image.width,
      height: image.height,
      format: .rgba8UnormSRGB,
      usage: [.shaderRead],
      shared: true
    )
    try created.upload(
      width: image.width, height: image.height, bytes: image.bytes, bytesPerRow: image.width * 4)
    imageTextures[index] = created
  }

  func appendDummyImage() {
    imageTextures.append(dummyImageTexture)
  }

  func setDummyImage(at index: Int) {
    guard index >= 0 && index < imageTextures.count else { return }
    imageTextures[index] = dummyImageTexture
  }

  func truncateImages(to count: Int) {
    let clamped = max(count, 0)
    if clamped < imageTextures.count {
      imageTextures.removeSubrange(clamped..<imageTextures.count)
    }
  }

  func glyphTexture(at pageIndex: Int) -> MetalOwnedTexture {
    guard pageIndex >= 0 && pageIndex < glyphTextures.count else {
      return dummyGlyphTexture
    }
    return glyphTextures[pageIndex]
  }

  func imageTexture(at pageIndex: Int) -> MetalOwnedTexture {
    guard pageIndex >= 0 && pageIndex < imageTextures.count else {
      return dummyImageTexture
    }
    return imageTextures[pageIndex]
  }

  private static func validateGlyphPage(_ page: GlyphPage) throws(MetalError) {
    let (expected, overflow) = page.width.multipliedReportingOverflow(by: page.height)
    guard !overflow && page.bytes.count >= expected else {
      throw .resourceCreationFailed(
        "GlyphPage buffer too small: got \(page.bytes.count), need \(page.width)x\(page.height)"
      )
    }
  }

  private static func validateImage(_ image: RGBA8Framebuffer) throws(MetalError) {
    let (pixels, pOv) = image.width.multipliedReportingOverflow(by: image.height)
    let (expected, bOv) = pixels.multipliedReportingOverflow(by: 4)
    guard !pOv && !bOv && image.bytes.count >= expected else {
      throw .resourceCreationFailed(
        "Image buffer too small: got \(image.bytes.count), need \(image.width)x\(image.height)"
      )
    }
  }
}

// MARK: - Windfoil Outlines & Isolated Layer Targets

extension MetalResourcePool {
  var activeOutlineTexture: MetalOwnedTexture {
    outlineTexture ?? dummyOutlineTexture
  }

  /// Packs a `WindfoilOutlineStore` into a 1024-wide `RGBA32Uint` texture matching
  /// `WebGPUResourcePool.uploadOutlineStore(_:)` bit-for-bit.
  func uploadOutlineStore(_ store: WindfoilOutlineStore?) throws(MetalError) {
    guard let store, !store.records.isEmpty else {
      outlineTexture = nil
      return
    }
    let recordCount = store.records.count
    var texels = [SIMD4<UInt32>](repeating: .zero, count: recordCount)
    for recIdx in 0..<recordCount {
      let pieces = store.records[recIdx]
      let bandEntryIndex = UInt32(texels.count)
      let curveStartIndex = bandEntryIndex + 1
      texels[recIdx] = SIMD4(bandEntryIndex, 1, 0, 0)
      texels.append(SIMD4(curveStartIndex, UInt32(pieces.count), 0, 0))
      var sortedPieces = pieces
      if sortedPieces.count > 4 {
        sortedPieces.sort { lhs, rhs in
          max(lhs.p0.x, max(lhs.p1.x, lhs.p2.x)) > max(rhs.p0.x, max(rhs.p1.x, rhs.p2.x))
        }
      }
      for p in sortedPieces {
        let rightEdge = max(p.p0.x, max(p.p1.x, p.p2.x))
        texels.append(
          SIMD4(p.p0.x.bitPattern, p.p0.y.bitPattern, p.p1.x.bitPattern, p.p1.y.bitPattern)
        )
        texels.append(SIMD4(p.p2.x.bitPattern, p.p2.y.bitPattern, 0, rightEdge.bitPattern))
      }
    }
    try uploadPackedOutlineSIMD4(texels)
  }

  /// Uploads raw `UInt32` packed Windfoil words (4 `UInt32` = 1 `RGBA32Uint` texel, 1024 wide).
  func uploadPackedOutlineWords(_ words: [UInt32]) throws(MetalError) {
    guard !words.isEmpty else {
      outlineTexture = nil
      return
    }
    let texelCount = (words.count + 3) / 4
    var texels: [SIMD4<UInt32>] = []
    texels.reserveCapacity(texelCount)
    for t in 0..<texelCount {
      let base = t * 4
      let x = words[base]
      let y = (base + 1) < words.count ? words[base + 1] : 0
      let z = (base + 2) < words.count ? words[base + 2] : 0
      let w = (base + 3) < words.count ? words[base + 3] : 0
      texels.append(SIMD4(x, y, z, w))
    }
    try uploadPackedOutlineSIMD4(texels)
  }

  func uploadPackedOutlineSIMD4(_ texels: [SIMD4<UInt32>]) throws(MetalError) {
    guard !texels.isEmpty else {
      outlineTexture = nil
      return
    }
    let width = Self.outlineRowWidth
    let rows = max((texels.count + width - 1) / width, 1)
    let totalTexels = rows * width
    var padded = texels
    if padded.count < totalTexels {
      padded.append(
        contentsOf: repeatElement(SIMD4<UInt32>.zero, count: totalTexels - padded.count))
    }
    let tex = try MetalOwnedTexture(
      context: context,
      width: width,
      height: rows,
      format: .rgba32Uint,
      usage: [.shaderRead],
      shared: true
    )
    #if canImport(CSerenaMetal)
      let ok: Int32 = padded.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return 0 }
        return unsafe serena_metal_texture_upload(
          tex.handle.opaque, 0, 0, UInt32(width), UInt32(rows), base, width * 16)
      }
      guard ok != 0 else {
        throw .resourceCreationFailed("Failed to upload Windfoil outline RGBA32Uint texture")
      }
    #endif
    outlineTexture = tex
  }

  func ensureLayerTarget(
    targetID: UInt64,
    width: Int,
    height: Int
  ) throws(MetalError) -> (texture: MetalOwnedTexture, isFresh: Bool) {
    if let cached = layerTargetCache[targetID],
      cached.width >= width && cached.height >= height
    {
      return (cached, false)
    }
    let bucket = Self.bucketDimensions(width: max(width, 1), height: max(height, 1))
    let maxDim = context.adapterInfo.maxTextureDimension2D
    let tex = try MetalOwnedTexture(
      context: context,
      width: min(max(bucket.width, 1), maxDim),
      height: min(max(bucket.height, 1), maxDim),
      format: .rgba16Float,
      usage: [.renderTarget, .shaderRead],
      shared: false
    )
    layerTargetCache[targetID] = tex
    return (tex, true)
  }

  func makeScratchLinearTarget(width: Int, height: Int) throws(MetalError) -> MetalOwnedTexture {
    try MetalOwnedTexture(
      context: context,
      width: max(width, 1),
      height: max(height, 1),
      format: .rgba16Float,
      usage: [.renderTarget, .shaderRead],
      shared: false
    )
  }

  func pruneLayerTargets(keeping activeIDs: Set<UInt64>) -> Set<UInt64> {
    if layerTargetCache.count <= 32 { return [] }
    var evicted: Set<UInt64> = []
    for key in layerTargetCache.keys where !activeIDs.contains(key) {
      evicted.insert(key)
    }
    for key in evicted {
      layerTargetCache.removeValue(forKey: key)
    }
    return evicted
  }

  static func bucketDimensions(width: Int, height: Int) -> (width: Int, height: Int) {
    let bw = ((max(width, 0) + layerBucketSize - 1) / layerBucketSize) * layerBucketSize
    let bh = ((max(height, 0) + layerBucketSize - 1) / layerBucketSize) * layerBucketSize
    return (bw, bh)
  }
}
