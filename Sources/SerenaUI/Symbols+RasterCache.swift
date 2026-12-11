public import SerenaCore
public import SerenaImage
public import SerenaRender
private import Synchronization

/// Cached HiDPI rasterized vector symbol paired with its content-addressed `ImageKey`.
public struct CachedSymbolRaster: Sendable {
  public let key: ImageKey
  public let framebuffer: RGBA8Framebuffer

  public init(key: ImageKey, framebuffer: RGBA8Framebuffer) {
    self.key = key
    self.framebuffer = framebuffer
  }
}

/// Bounded `Mutex`-guarded LRU cache of HiDPI rasterized `SymbolIcon` bitmaps.
public final class SymbolRasterCache: Sendable {
  public static let shared = SymbolRasterCache()

  public struct Stats: Sendable, Equatable {
    public let entryCount: Int
    public let currentBytes: Int
    public let hits: UInt64
    public let misses: UInt64
    public let evictions: UInt64
  }

  internal struct CacheKey: Hashable, Sendable {
    let svgHashLo: UInt64
    let svgHashHi: UInt64
    let pixelWidth: Int
    let pixelHeight: Int
    let strokeQuantized: UInt16
    let strokeScaleQuantized: UInt16
    let renderingMode: SymbolRenderingMode
    let primaryRGBA: UInt32
    let secondaryRGBA: UInt32
    let tertiaryRGBA: UInt32
    let colorMask: UInt8
  }

  private struct Slot {
    var key: CacheKey
    var value: CachedSymbolRaster?
    var bytes: Int
    var prev: Int
    var next: Int
    var alive: Bool
  }

  private struct State: Sendable {
    var slots: [Slot] = []
    var freeSlots: [Int] = []
    var indexByKey: [CacheKey: Int] = [:]
    var head: Int = -1
    var tail: Int = -1
    var entryCount: Int = 0
    var currentBytes: Int = 0
    var hits: UInt64 = 0
    var misses: UInt64 = 0
    var evictions: UInt64 = 0
  }

  public let maxEntries: Int
  public let maxBytes: Int
  private let state = Mutex(State())

  public init(maxEntries: Int = 512, maxBytes: Int = 16 * 1_024 * 1_024) {
    self.maxEntries = max(maxEntries, 1)
    self.maxBytes = max(maxBytes, 1)
  }

  public var stats: Stats {
    state.withLock { s in
      Stats(
        entryCount: s.entryCount,
        currentBytes: s.currentBytes,
        hits: s.hits,
        misses: s.misses,
        evictions: s.evictions
      )
    }
  }

  internal var retainedValueSlotCount: Int {
    state.withLock { s in
      s.slots.reduce(0) { $0 + ($1.value != nil ? 1 : 0) }
    }
  }

  public func clear() {
    state.withLock { s in
      s.slots.removeAll(keepingCapacity: false)
      s.freeSlots.removeAll(keepingCapacity: false)
      s.indexByKey.removeAll(keepingCapacity: false)
      s.head = -1
      s.tail = -1
      s.entryCount = 0
      s.currentBytes = 0
    }
  }

  /// Resolves or rasterizes `icon` at exact physical `(width, height)` pixels with optical stroke
  /// scaling and layered color substitution, caching the resulting `RGBA8Framebuffer` in LRU order.
  public func rasterize(
    icon: SymbolIcon,
    pixelSize: (width: Int, height: Int),
    strokeWidth: Float,
    renderingMode: SymbolRenderingMode,
    primaryColor: Color,
    secondaryColor: Color? = nil,
    tertiaryColor: Color? = nil
  ) -> CachedSymbolRaster? {
    let w = min(max(pixelSize.width, 1), ImageDecoder.maxDimension)
    let h = min(max(pixelSize.height, 1), ImageDecoder.maxDimension)
    let safeStroke =
      (strokeWidth.isFinite && strokeWidth > 0) ? strokeWidth : icon.defaultStrokeWidth
    let quantizedStroke = (safeStroke * 20.0).rounded() / 20.0
    let rawStrokeBucket = (Double(quantizedStroke) * 20.0).rounded()
    let strokeBucket =
      rawStrokeBucket.isFinite
      ? UInt16(min(max(rawStrokeBucket, 1.0), 65_535.0)) : 40
    let strokeScale = quantizedStroke / max(icon.defaultStrokeWidth, 1e-3)
    let rawScaleBucket = (Double(strokeScale) * 100.0).rounded()
    let scaleBucket =
      rawScaleBucket.isFinite
      ? UInt16(min(max(rawScaleBucket, 1.0), 65_535.0)) : 100

    let (options, primaryPacked, secondaryPacked, tertiaryPacked, colorMask) = Self.buildOptions(
      strokeScale: strokeScale,
      renderingMode: renderingMode,
      primaryColor: primaryColor,
      secondaryColor: secondaryColor,
      tertiaryColor: tertiaryColor
    )

    let svgBytes = icon.fullSVGBytes(strokeWidth: icon.defaultStrokeWidth)
    let svgKey = ImageKey.from(bytes: svgBytes, targetWidth: w, targetHeight: h)
    let cacheKey = CacheKey(
      svgHashLo: svgKey.lo,
      svgHashHi: svgKey.hi,
      pixelWidth: w,
      pixelHeight: h,
      strokeQuantized: strokeBucket,
      strokeScaleQuantized: scaleBucket,
      renderingMode: renderingMode,
      primaryRGBA: primaryPacked,
      secondaryRGBA: secondaryPacked,
      tertiaryRGBA: tertiaryPacked,
      colorMask: colorMask
    )

    if let hit = lookupAndPromote(cacheKey) {
      return hit
    }

    guard
      let fb = try? SVGRasterizer.rasterize(
        svgBytes,
        targetSize: (width: w, height: h),
        options: options
      )
    else {
      return nil
    }

    let imageKey = Self.deriveImageKey(baseKey: svgKey, cacheKey: cacheKey)
    let raster = CachedSymbolRaster(key: imageKey, framebuffer: fb)
    insert(raster, for: cacheKey)
    return raster
  }

  private func lookupAndPromote(_ key: CacheKey) -> CachedSymbolRaster? {
    state.withLock { s in
      guard let idx = s.indexByKey[key], let value = s.slots[idx].value else {
        s.misses &+= 1
        return nil
      }
      s.hits &+= 1
      Self.moveToHead(idx, in: &s)
      return value
    }
  }

  private func insert(_ raster: CachedSymbolRaster, for key: CacheKey) {
    let byteCount = max(raster.framebuffer.bytes.count, 1)
    state.withLock { s in
      if let existing = s.indexByKey[key] {
        Self.moveToHead(existing, in: &s)
        return
      }
      guard byteCount <= maxBytes else { return }
      while s.entryCount >= maxEntries || (s.currentBytes + byteCount) > maxBytes {
        guard Self.evictTail(in: &s) else { break }
      }
      let slotIdx: Int
      if let recycled = s.freeSlots.popLast() {
        slotIdx = recycled
        s.slots[slotIdx] = Slot(
          key: key, value: raster, bytes: byteCount, prev: -1, next: s.head, alive: true
        )
      } else {
        slotIdx = s.slots.count
        s.slots.append(
          Slot(key: key, value: raster, bytes: byteCount, prev: -1, next: s.head, alive: true)
        )
      }
      if s.head != -1 {
        s.slots[s.head].prev = slotIdx
      } else {
        s.tail = slotIdx
      }
      s.head = slotIdx
      s.indexByKey[key] = slotIdx
      s.entryCount += 1
      s.currentBytes += byteCount
    }
  }

  private static func moveToHead(_ idx: Int, in s: inout State) {
    guard s.head != idx else { return }
    let prev = s.slots[idx].prev
    let next = s.slots[idx].next
    if prev != -1 { s.slots[prev].next = next }
    if next != -1 { s.slots[next].prev = prev }
    if s.tail == idx { s.tail = prev }
    s.slots[idx].prev = -1
    s.slots[idx].next = s.head
    if s.head != -1 { s.slots[s.head].prev = idx }
    s.head = idx
  }

  private static func evictTail(in s: inout State) -> Bool {
    let victim = s.tail
    guard victim != -1 else { return false }
    let prev = s.slots[victim].prev
    if prev != -1 {
      s.slots[prev].next = -1
    } else {
      s.head = -1
    }
    s.tail = prev
    s.indexByKey.removeValue(forKey: s.slots[victim].key)
    s.currentBytes -= s.slots[victim].bytes
    s.entryCount -= 1
    s.evictions &+= 1
    s.slots[victim].value = nil
    s.slots[victim].bytes = 0
    s.slots[victim].alive = false
    s.freeSlots.append(victim)
    return true
  }
}

extension SymbolRasterCache {
  /// Converts premultiplied linear `SerenaCore.Color` to straight sRGB `[0...1]` components.
  internal static func straightSRGB(from color: Color) -> SIMD4<Float> {
    let alpha = color.alpha.isFinite ? min(max(color.alpha, 0.0), 1.0) : 0.0
    guard alpha > 1e-6 else { return SIMD4(0, 0, 0, 0) }
    let linR = color.red.isFinite ? min(max(color.red / alpha, 0.0), 1.0) : 0.0
    let linG = color.green.isFinite ? min(max(color.green / alpha, 0.0), 1.0) : 0.0
    let linB = color.blue.isFinite ? min(max(color.blue / alpha, 0.0), 1.0) : 0.0
    return SIMD4(
      RGBA8Framebuffer.linearToSRGB(linR),
      RGBA8Framebuffer.linearToSRGB(linG),
      RGBA8Framebuffer.linearToSRGB(linB),
      alpha
    )
  }

  internal static func buildOptions(
    strokeScale: Float,
    renderingMode: SymbolRenderingMode,
    primaryColor: Color,
    secondaryColor: Color?,
    tertiaryColor: Color?
  ) -> (SVGRasterOptions, UInt32, UInt32, UInt32, UInt8) {
    switch renderingMode {
    case .monochrome:
      let white = SIMD4<Float>(1, 1, 1, 1)
      let opts = SVGRasterOptions(
        strokeWidthScale: strokeScale,
        currentColor: white,
        preserveMulticolor: false
      )
      return (opts, 0xFFFF_FFFF, 0, 0, 0x01)

    case .hierarchical:
      let p = straightSRGB(from: primaryColor)
      let s = SIMD4<Float>(p.x, p.y, p.z, p.w * 0.55)
      let t = SIMD4<Float>(p.x, p.y, p.z, p.w * 0.30)
      let opts = SVGRasterOptions(
        strokeWidthScale: strokeScale,
        currentColor: p,
        secondaryColor: s,
        tertiaryColor: t,
        preserveMulticolor: false
      )
      return (opts, packSRGB(p), packSRGB(s), packSRGB(t), 0x07)

    case .palette:
      let p = straightSRGB(from: primaryColor)
      let s = secondaryColor.map(straightSRGB(from:)) ?? SIMD4<Float>(p.x, p.y, p.z, p.w * 0.60)
      let t =
        tertiaryColor.map(straightSRGB(from:))
        ?? secondaryColor.map(straightSRGB(from:))
        ?? SIMD4<Float>(p.x, p.y, p.z, p.w * 0.35)
      let opts = SVGRasterOptions(
        strokeWidthScale: strokeScale,
        currentColor: p,
        secondaryColor: s,
        tertiaryColor: t,
        preserveMulticolor: false
      )
      return (opts, packSRGB(p), packSRGB(s), packSRGB(t), 0x07)

    case .multicolor:
      let p = straightSRGB(from: primaryColor)
      let opts = SVGRasterOptions(
        strokeWidthScale: strokeScale,
        currentColor: p,
        preserveMulticolor: true
      )
      return (opts, packSRGB(p), 0, 0, 0x01)
    }
  }

  private static func packSRGB(_ c: SIMD4<Float>) -> UInt32 {
    let r = UInt32(RGBA8Framebuffer.quantizeByte(c.x))
    let g = UInt32(RGBA8Framebuffer.quantizeByte(c.y))
    let b = UInt32(RGBA8Framebuffer.quantizeByte(c.z))
    let a = UInt32(RGBA8Framebuffer.quantizeByte(c.w))
    return (r << 24) | (g << 16) | (b << 8) | a
  }

  internal static func deriveImageKey(baseKey: ImageKey, cacheKey: CacheKey) -> ImageKey {
    var mix = [UInt8](repeating: 0, count: 34)
    writeU64(baseKey.lo, to: &mix, at: 0)
    writeU64(baseKey.hi, to: &mix, at: 8)
    mix[16] = UInt8(cacheKey.strokeQuantized & 0xFF)
    mix[17] = UInt8((cacheKey.strokeQuantized >> 8) & 0xFF)
    mix[18] = cacheKey.renderingMode.rawValue
    mix[19] = cacheKey.colorMask
    writeU32(cacheKey.primaryRGBA, to: &mix, at: 20)
    writeU32(cacheKey.secondaryRGBA, to: &mix, at: 24)
    writeU32(cacheKey.tertiaryRGBA, to: &mix, at: 28)
    mix[32] = UInt8(cacheKey.strokeScaleQuantized & 0xFF)
    mix[33] = UInt8((cacheKey.strokeScaleQuantized >> 8) & 0xFF)
    return ImageKey.from(
      bytes: mix,
      targetWidth: cacheKey.pixelWidth,
      targetHeight: cacheKey.pixelHeight
    )
  }

  private static func writeU64(_ value: UInt64, to buf: inout [UInt8], at offset: Int) {
    for i in 0..<8 {
      buf[offset + i] = UInt8((value >> UInt64(i * 8)) & 0xFF)
    }
  }

  private static func writeU32(_ value: UInt32, to buf: inout [UInt8], at offset: Int) {
    for i in 0..<4 {
      buf[offset + i] = UInt8((value >> UInt32(i * 8)) & 0xFF)
    }
  }
}
