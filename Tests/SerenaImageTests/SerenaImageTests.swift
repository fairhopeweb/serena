import SerenaImage
import SerenaRender
import Testing

@Suite("SerenaImage Core, SVG, Mipmaps, Atlas, & Cache")
struct SerenaImageTests {
  @Test("Format detection identifies PNG, JPEG, WebP, SVG, and unknown bytes")
  func detectFormats() {
    #expect(ImageDecoder.detectFormat([]) == .unknown)
    #expect(ImageDecoder.detectFormat([0x00, 0x01, 0x02]) == .unknown)
    #expect(ImageDecoder.detectFormat(PNGCodec.signature) == .png)
    #expect(ImageDecoder.detectFormat([0xFF, 0xD8, 0xFF, 0xE0]) == .jpeg)
    #expect(ImageDecoder.detectFormat(Array("RIFF\u{10}\0\0\0WEBP".utf8)) == .webp)
    #expect(ImageDecoder.detectFormat(Array("<svg viewBox=\"0 0 10 10\"></svg>".utf8)) == .svg)
    #expect(
      ImageDecoder.detectFormat(Array("  \n<?xml version=\"1.0\"?>\n<svg></svg>".utf8)) == .svg
    )
    let bomSVG: [UInt8] = [0xEF, 0xBB, 0xBF] + Array("<SVG/>".utf8)
    #expect(ImageDecoder.detectFormat(bomSVG) == .svg)
    #expect(ImageDecoder.detectFormat(Array("<svgfoo></svgfoo>".utf8)) == .unknown)
  }

  @Test("ImageKey FNV-1a 128-bit hash distinguishes payloads and target dimensions")
  func imageKeyHashing() {
    let a = ImageKey.from(bytes: Array("hello".utf8))
    let aAgain = ImageKey.from(bytes: Array("hello".utf8))
    let b = ImageKey.from(bytes: Array("hellp".utf8))
    let sized = ImageKey.from(bytes: Array("hello".utf8), targetWidth: 32, targetHeight: 32)
    #expect(a == aAgain)
    #expect(a != b)
    #expect(a.lo != b.lo || a.hi != b.hi)
    #expect(a != sized)
    #expect(sized.targetWidth == 32 && sized.targetHeight == 32)
  }

  @Test("ImageDecoder decodes PNG round-trip and maps PNG errors cleanly")
  func pngRoundTripAndErrors() throws {
    var src = RGBA8Framebuffer(width: 4, height: 3)
    for y in 0..<3 {
      for x in 0..<4 {
        src.setPixel(
          x: x,
          y: y,
          RGBA8Pixel(r: UInt8(x * 70), g: UInt8(y * 90), b: 180, a: UInt8(120 + x * 40))
        )
      }
    }
    let png = PNGCodec.encode(src)
    let decoded = try ImageDecoder.decode(png)
    #expect(decoded == src)

    #expect(throws: ImageError.emptyInput) {
      _ = try ImageDecoder.decode([])
    }
    #expect(throws: ImageError.unsupportedFormat) {
      _ = try ImageDecoder.decode([1, 2, 3, 4])
    }

    var badCRC = png
    badCRC[badCRC.count - 1] ^= 0xFF
    #expect(throws: ImageError.self) {
      _ = try ImageDecoder.decode(badCRC)
    }

    // Crafted PNG IHDR with 20_000 x 20_000 dims fails with dimensionsTooLarge before inflate.
    var huge =
      PNGCodec.signature + [
        0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52,
        0, 0, 0x4E, 0x20, 0, 0, 0x4E, 0x20,
        8, 6, 0, 0, 0, 0, 0, 0, 0,
      ]
    huge.append(contentsOf: [0, 0, 0, 0])
    #expect(throws: ImageError.dimensionsTooLarge(width: 20_000, height: 20_000)) {
      _ = try ImageDecoder.decode(huge)
    }
  }

  @Test("SVG rasterizer renders circle, rounded rect, and path curves with 4x4 AA")
  func svgBasicShapesAndCurves() throws {
    let circleSVG = Array(
      """
      <svg viewBox="0 0 32 32" width="32" height="32">
        <circle cx="16" cy="16" r="12" fill="#ff0000"/>
      </svg>
      """.utf8
    )
    let circleFB = try ImageDecoder.decode(circleSVG)
    #expect(circleFB.width == 32 && circleFB.height == 32)
    #expect(circleFB.pixel(x: 16, y: 16) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    #expect(circleFB.pixel(x: 0, y: 0) == .clear)
    var sawPartialAlpha = false
    for y in 0..<32 {
      for x in 0..<32 {
        let a = circleFB.pixel(x: x, y: y).a
        if a > 0 && a < 255 { sawPartialAlpha = true }
      }
    }
    #expect(sawPartialAlpha)

    let rectSVG = Array(
      """
      <svg viewBox="0 0 32 32">
        <rect x="2" y="2" width="28" height="28" rx="8" fill="rgb(0, 128, 255)"/>
      </svg>
      """.utf8
    )
    let rectFB = try SVGRasterizer.rasterize(rectSVG, targetSize: (32, 32))
    #expect(rectFB.pixel(x: 16, y: 16) == RGBA8Pixel(r: 0, g: 128, b: 255, a: 255))
    #expect(rectFB.pixel(x: 2, y: 2).a == 0)

    let pathSVG = Array(
      """
      <svg viewBox="0 0 40 40">
        <path d="M4,4 H36 V20 Q36,36 20,36 C8,36 4,28 4,20 Z" fill="lime"/>
      </svg>
      """.utf8
    )
    let pathFB = try SVGRasterizer.rasterize(pathSVG, targetSize: (40, 40))
    #expect(pathFB.pixel(x: 20, y: 16) == RGBA8Pixel(r: 0, g: 255, b: 0, a: 255))
    #expect(pathFB.pixel(x: 38, y: 38) == .clear)
  }

  @Test(
    "SVG rasterizer supports evenodd donut holes, group transforms/opacity, strokes, and viewBox")
  func svgEvenOddGroupsAndScaling() throws {
    let donutSVG = Array(
      """
      <svg viewBox="0 0 24 24">
        <defs><rect x="0" y="0" width="24" height="24" fill="red"/></defs>
        <path fill="#00ff00" fill-rule="evenodd"
              d="M2,2 H22 V22 H2 Z M8,8 H16 V16 H8 Z"/>
      </svg>
      """.utf8
    )
    let scaled = try ImageDecoder.decode(donutSVG, targetSize: (48, 48))
    #expect(scaled.width == 48 && scaled.height == 48)
    // Outer ring filled, inner donut hole transparent, defs ignored.
    #expect(scaled.pixel(x: 10, y: 24) == RGBA8Pixel(r: 0, g: 255, b: 0, a: 255))
    #expect(scaled.pixel(x: 24, y: 24) == .clear)

    let groupSVG = Array(
      """
      <svg viewBox="0 0 32 32">
        <g transform="translate(8, 8)" opacity="0.5" fill="#fff">
          <rect x="0" y="0" width="16" height="16"/>
        </g>
        <line x1="2" y1="28" x2="30" y2="28" stroke="#00f" stroke-width="2"/>
        <polygon points="2,2 6,2 4,6" fill="rgba(255, 0, 0, 1)"/>
      </svg>
      """.utf8
    )
    let gFB = try SVGRasterizer.rasterize(groupSVG, targetSize: (32, 32))
    let center = gFB.pixel(x: 16, y: 16)
    #expect(center.a >= 126 && center.a <= 130)
    // Straight sRGB output matching PNG/JPEG/WebP convention (no double-premultiplication).
    #expect(center.r == 255 && center.g == 255 && center.b == 255)
    #expect(gFB.pixel(x: 16, y: 28).b > 200)
    #expect(gFB.pixel(x: 4, y: 3).r > 200)
  }

  @Test("SVG rasterizer safely handles malformed and oversized inputs")
  func svgSafetyChecks() {
    #expect(throws: ImageError.self) {
      _ = try SVGRasterizer.rasterize(Array("<div>not svg</div>".utf8))
    }
    #expect(throws: ImageError.dimensionsTooLarge(width: 20_000, height: 10)) {
      _ = try SVGRasterizer.rasterize(
        Array("<svg viewBox=\"0 0 10 10\"/>".utf8),
        targetSize: (20_000, 10)
      )
    }
    // Truncated / malformed / huge-coordinate SVG attributes must not crash or trap.
    let broken = Array("<svg width=\"16\" height=\"16\"><path d=\"M0,0 L16,16 C1,2".utf8)
    let result = try? SVGRasterizer.rasterize(broken)
    #expect(result != nil)
    #expect(result?.width == 16 && result?.height == 16)

    let hugeCoords = Array(
      """
      <svg width="16" height="16">
        <rect x="-1e30" y="-1e30" width="2e30" height="2e30" fill="#ff0000"/>
      </svg>
      """.utf8
    )
    let hugeFB = try? SVGRasterizer.rasterize(hugeCoords)
    #expect(hugeFB != nil)
    #expect(hugeFB?.pixel(x: 8, y: 8) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
  }
}

@Suite("SerenaImage Mipmaps, Atlas, & Async Cache")
struct SerenaImageAtlasCacheTests {
  @Test("MipmapChain downsamples in linear light and conserves odd-dimension & alpha energy")
  func mipmapChainLinearLight() {
    // 2x2 black/white checkerboard -> linear 0.5 -> ~188 sRGB (NOT 128!).
    var checker = RGBA8Framebuffer(width: 2, height: 2)
    checker.setPixel(x: 0, y: 0, .black)
    checker.setPixel(x: 1, y: 0, .white)
    checker.setPixel(x: 0, y: 1, .white)
    checker.setPixel(x: 1, y: 1, .black)

    let chain = MipmapChain(source: checker)
    #expect(chain.levelCount == 2)
    let mip1 = chain.levels[1]
    #expect(mip1.width == 1 && mip1.height == 1)
    let px = mip1.pixel(x: 0, y: 0)
    #expect(px.r >= 187 && px.r <= 189)
    #expect(px.g == px.r && px.b == px.r && px.a == 255)

    // Premultiplied alpha averaging prevents green halo from transparent green neighbor.
    var alphaEdge = RGBA8Framebuffer(width: 2, height: 2)
    alphaEdge.setPixel(x: 0, y: 0, RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    alphaEdge.setPixel(x: 1, y: 0, RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
    alphaEdge.setPixel(x: 0, y: 1, RGBA8Pixel(r: 0, g: 255, b: 0, a: 0))
    alphaEdge.setPixel(x: 1, y: 1, RGBA8Pixel(r: 0, g: 255, b: 0, a: 0))
    let alphaMip = MipmapChain(source: alphaEdge).levels[1].pixel(x: 0, y: 0)
    #expect(alphaMip.r == 255 && alphaMip.g == 0 && alphaMip.b == 0)
    #expect(alphaMip.a >= 127 && alphaMip.a <= 128)

    // Odd-dimension 3x3 with 1/3 white pixels -> linear 1/3 -> sRGB ~156.
    var odd = RGBA8Framebuffer(width: 3, height: 3, clear: .black)
    odd.setPixel(x: 0, y: 0, .white)
    odd.setPixel(x: 1, y: 1, .white)
    odd.setPixel(x: 2, y: 2, .white)
    let oddChain = MipmapChain(source: odd)
    #expect(oddChain.levelCount == 2)
    let oddPx = oddChain.levels[1].pixel(x: 0, y: 0)
    #expect(oddPx.r >= 154 && oddPx.r <= 158)

    // Optimal level selection avoids upscaling blur.
    let large = RGBA8Framebuffer(width: 64, height: 32, clear: .white)
    let largeChain = MipmapChain(source: large)
    #expect(largeChain.levelCount == 7)
    #expect(largeChain.level(forDisplaySize: (64, 32)).width == 64)
    #expect(largeChain.level(forDisplaySize: (24, 12)).width == 32)
    #expect(largeChain.level(forDisplaySize: (16, 8)).width == 16)
    #expect(largeChain.level(forDisplaySize: (1, 1)).width == 1)
  }

  @Test("ImageAtlas packs with 1px gutters, tracks dirty rects, and evicts LRU under byte budget")
  func imageAtlasPackingAndLRU() {
    var atlas = ImageAtlas(pageWidth: 32, pageHeight: 32, maxBytes: 1_536)
    let red = RGBA8Framebuffer(
      width: 10,
      height: 10,
      clear: RGBA8Pixel(r: 255, g: 0, b: 0, a: 255)
    )
    let blue = RGBA8Framebuffer(
      width: 10,
      height: 10,
      clear: RGBA8Pixel(r: 0, g: 0, b: 255, a: 255)
    )
    let green = RGBA8Framebuffer(
      width: 10,
      height: 10,
      clear: RGBA8Pixel(r: 0, g: 255, b: 0, a: 255)
    )
    let yellow = RGBA8Framebuffer(
      width: 10,
      height: 10,
      clear: RGBA8Pixel(r: 255, g: 255, b: 0, a: 255)
    )

    let kRed = ImageKey.from(bytes: [1])
    let kBlue = ImageKey.from(bytes: [2])
    let kGreen = ImageKey.from(bytes: [3])
    let kYellow = ImageKey.from(bytes: [4])

    let aRed = atlas.insert(key: kRed, framebuffer: red)
    let aBlue = atlas.insert(key: kBlue, framebuffer: blue)
    #expect(aRed != nil && aBlue != nil)
    if let r = aRed, let b = aBlue {
      // 1px gutter isolation horizontally & along borders.
      #expect(r.x == 1 && r.y == 1)
      #expect(b.x >= r.x + r.width + 1)
      #expect(r.uvRect.x >= 0 && r.uvRect.z <= 1 && r.uvRect.x < r.uvRect.z)
      #expect(r.uvRect.y >= 0 && r.uvRect.w <= 1 && r.uvRect.y < r.uvRect.w)
      let page0 = atlas.pages[0]
      #expect(page0.pixel(x: r.x, y: r.y) == RGBA8Pixel(r: 255, g: 0, b: 0, a: 255))
      #expect(page0.pixel(x: r.x + r.width, y: r.y) == .clear)
      #expect(page0.pixel(x: 0, y: 0) == .clear)
    }

    let dirty = atlas.consumeDirtyRects()
    #expect(dirty.count == 1)
    #expect(atlas.consumeDirtyRects().isEmpty)

    // Touch kRed so kBlue becomes LRU, then insert kGreen (1200 B) and kYellow (exceeds 1536 B).
    #expect(atlas.lookup(key: kRed) != nil)
    #expect(atlas.insert(key: kGreen, framebuffer: green) != nil)
    #expect(atlas.insert(key: kYellow, framebuffer: yellow) != nil)
    #expect(atlas.evictionCount >= 1)
    #expect(atlas.decodedBytesUsed <= 1_536)
    #expect(atlas.lookup(key: kBlue) == nil)
    #expect(atlas.lookup(key: kRed) != nil)
    #expect(atlas.lookup(key: kYellow) != nil)

    // Oversized image for page returns nil cleanly.
    let huge = RGBA8Framebuffer(width: 40, height: 10)
    #expect(atlas.insert(key: ImageKey.from(bytes: [99]), framebuffer: huge) == nil)

    // Multi-page shelf packing & page-level LRU eviction (2 pages max of 16x16 = 2048 B).
    var multi = ImageAtlas(pageWidth: 16, pageHeight: 16, maxBytes: 2_048)
    let tile = RGBA8Framebuffer(width: 12, height: 12, clear: .white)
    let p0Key = ImageKey.from(bytes: [10])
    let p1Key = ImageKey.from(bytes: [11])
    let p2Key = ImageKey.from(bytes: [12])
    let alloc0 = multi.insert(key: p0Key, framebuffer: tile)
    let alloc1 = multi.insert(key: p1Key, framebuffer: tile)
    #expect(alloc0?.pageIndex == 0 && alloc1?.pageIndex == 1)
    #expect(multi.pageCount == 2)
    // Touch page 0 so page 1 is evicted when inserting p2Key.
    #expect(multi.lookup(key: p0Key) != nil)
    let alloc2 = multi.insert(key: p2Key, framebuffer: tile)
    #expect(alloc2?.pageIndex == 1)
    #expect(multi.lookup(key: p0Key) != nil)
    #expect(multi.lookup(key: p1Key) == nil)
    #expect(multi.evictionCount >= 1)
  }

  @Test("ImageCache decodeAsync runs concurrently, deduplicates in-flight work, and enforces LRU")
  func imageCacheAsyncDeduplicationAndLRU() async throws {
    let svg = Array(
      """
      <svg viewBox="0 0 16 16"><circle cx="8" cy="8" r="6" fill="#3366ff"/></svg>
      """.utf8
    )
    let cache = ImageCache(maxBytes: 2_048)

    let results = try await withThrowingTaskGroup(
      of: (key: ImageKey, framebuffer: RGBA8Framebuffer).self
    ) { group in
      for _ in 0..<12 {
        group.addTask {
          try await cache.decodeAsync(svg, targetSize: (16, 16))
        }
      }
      var collected: [(key: ImageKey, framebuffer: RGBA8Framebuffer)] = []
      for try await item in group {
        collected.append(item)
      }
      return collected
    }

    #expect(results.count == 12)
    let firstKey = results[0].key
    let firstFB = results[0].framebuffer
    for item in results {
      #expect(item.key == firstKey)
      #expect(item.framebuffer == firstFB)
    }
    let statsAfterBurst = cache.stats
    #expect(statsAfterBurst.decodeCount == 1)
    #expect(statsAfterBurst.cacheHitCount + statsAfterBurst.inFlightDeduplicatedCount == 11)

    // Cached repeat call hits immediately without decoding again.
    let repeatResult = try await cache.decodeAsync(svg, targetSize: (16, 16))
    #expect(repeatResult.framebuffer == firstFB)
    #expect(cache.stats.decodeCount == 1)

    // Insert 2 more 16x16 images (1024 B each) into a 2048 B budget -> evicts oldest entry.
    let svg2 = Array(
      "<svg viewBox=\"0 0 16 16\"><rect width=\"16\" height=\"16\" fill=\"red\"/></svg>".utf8)
    let svg3 = Array(
      "<svg viewBox=\"0 0 16 16\"><rect width=\"16\" height=\"16\" fill=\"green\"/></svg>".utf8)
    let r2 = try await cache.decodeAsync(svg2, targetSize: (16, 16))
    let r3 = try await cache.decodeAsync(svg3, targetSize: (16, 16))
    #expect(cache.stats.bytesUsed <= 2_048)
    #expect(cache.stats.evictionCount >= 1)
    #expect(cache.cached(for: r2.key) != nil)
    #expect(cache.cached(for: r3.key) != nil)
  }
}
