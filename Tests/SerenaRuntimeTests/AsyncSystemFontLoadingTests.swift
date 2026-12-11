import SerenaCore
import SerenaGPU
import SerenaLayout
import SerenaRef
import SerenaRender
import SerenaText
import Testing

@testable import SerenaRuntime

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite("Phase 28: Non-Blocking @concurrent System Font Loading & Runtime Cache Invalidation")
struct AsyncSystemFontLoadingTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test(
    ".asyncNonBlocking avoids @AppActor I/O, deduplicates, loads off-actor, and matches GPU/Ref"
  )
  @AppActor
  func asyncNonBlockingLoadsOffActorInvalidatesCachesAndMatchesGPURef() async throws {
    let dir = "/tmp/serena-p28-rt-\(UInt64.random(in: 1...UInt64.max))"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }

    try Data(AsyncFontFixture.makeWideBlockTTF(family: "RuntimeSynthFont")).write(
      to: URL(fileURLWithPath: "\(dir)/synth.ttf")
    )
    try Data(AsyncFontFixture.makeSbixEmojiTTF(family: "RuntimeSynthEmoji", scalar: 0x1F600)).write(
      to: URL(fileURLWithPath: "\(dir)/emoji.ttf")
    )

    let catalog = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    let gpuSession = await AppSession.start(
      width: 220, height: 84, clearColor: .black, preferNativeWebGPU: true,
      fontResolutionPolicy: .asyncNonBlocking, systemFontCatalog: catalog
    )
    if GPUTestEnvironment.requiresGPU {
      #expect(await gpuSession.isUsingHardwareGPU)
    }
    let refSession = await AppSession.start(
      width: 220, height: 84, clearColor: .black, preferNativeWebGPU: false,
      fontResolutionPolicy: .asyncNonBlocking, systemFontCatalog: catalog
    )
    let root = Self.makeTwoLineRoot()

    // Frame 1 (cold miss): returns immediately with ZERO disk I/O on @AppActor!
    _ = await gpuSession.commit(root: root, viewport: SIMD2(220, 84), scale: 1.0, at: 0.0)
    #expect(!catalog.stats.hasScannedDirectories)
    #expect(catalog.stats.fullFaceLoads == 0)

    _ = try await gpuSession.pipeline.renderFrame(at: 0.0)
    let coldGPUFB = await gpuSession.pipeline.framebuffer()

    let gpuTickets = gpuSession.drainPendingSystemFontLoads()
    #expect(gpuTickets.count == 2)
    #expect(
      gpuTickets.map(\.request).contains(
        .family(name: "RuntimeSynthFont", weight: .regular, style: .normal)
      )
    )
    #expect(
      gpuTickets.contains {
        if case .scriptFallback(0x1F600, .emoji, _, _) = $0.request { return true }
        return false
      }
    )
    #expect(gpuSession.drainPendingSystemFontLoads().isEmpty)

    for req in gpuTickets {
      let face = await Self.loadOffActor(request: req.request, catalog: catalog)
      #expect(face != nil)
      #expect(gpuSession.completeSystemFontLoad(req, face: face))
    }
    #expect(gpuSession.subtreeCache.emittedTextCacheByNodeID.isEmpty)
    #expect(gpuSession.subtreeCache.collectSubtreeCache.isEmpty)

    _ = await gpuSession.commit(root: root, viewport: SIMD2(220, 84), scale: 1.0, at: 0.016)
    _ = try await gpuSession.pipeline.renderFrame(at: 0.016)
    let loadedGPUFB = await gpuSession.pipeline.framebuffer()
    #expect(loadedGPUFB != coldGPUFB)

    // Warm catalog hit on refSession -> zero pending requests, exact GPU vs SerenaRef parity!
    _ = await refSession.commit(root: root, viewport: SIMD2(220, 84), scale: 1.0, at: 0.016)
    #expect(refSession.drainPendingSystemFontLoads().isEmpty)
    _ = try await refSession.pipeline.renderFrame(at: 0.016)
    let loadedRefFB = await refSession.pipeline.framebuffer()

    let diff = PixelDiff.compare(loadedGPUFB, loadedRefFB, channelTolerance: 1)
    #expect(diff.maxChannelDelta <= 1, "GPU vs Ref delta \(diff.maxChannelDelta)")
    #expect(Self.countCyanPixels(in: loadedGPUFB) > 40)
  }

  private static func makeTwoLineRoot() -> NodeDescriptor {
    let style = TextStyle(fontFamily: "RuntimeSynthFont", fontSize: 28, color: .white)
    return NodeDescriptor(
      id: 1,
      style: CompactStyle(
        direction: .column, padding: .all(8), gap: 6, width: .points(220), height: .points(84)
      ),
      visual: NodeVisual(background: Color.srgb(red: 0.06, green: 0.07, blue: 0.10)),
      children: [
        NodeDescriptor(
          id: 2,
          key: "line-1",
          style: CompactStyle(width: .points(200), height: .points(30)),
          text: ("A \u{1F600}", style),
          cacheToken: 101
        ),
        NodeDescriptor(
          id: 3,
          key: "line-2",
          style: CompactStyle(width: .points(200), height: .points(30)),
          text: ("A \u{1F600}", style),
          cacheToken: 102
        ),
      ]
    )
  }

  private static func countCyanPixels(in fb: RGBA8Framebuffer) -> Int {
    var count = 0
    for y in 0..<fb.height {
      for x in 0..<fb.width {
        let px = fb.pixel(x: x, y: y)
        if px.r < 70 && px.g > 180 && px.b > 200 { count += 1 }
      }
    }
    return count
  }

  enum Reset: CaseIterable, Sendable {
    case policy, locale, catalog
  }

  @Test("Session rejects stale loads after an epoch round trip", arguments: Reset.allCases)
  @AppActor
  func staleTicketCannotCompleteReissuedLoad(_ reset: Reset) async throws {
    let catalog = SystemFontCatalog(searchDirectories: [], useFontconfig: false)
    let session = await AppSession.start(
      width: 120, height: 40, preferNativeWebGPU: false,
      fontResolutionPolicy: .asyncNonBlocking, systemFontCatalog: catalog
    )
    let style = TextStyle(fontFamily: "RuntimeSynthFont", fontSize: 20)
    let root = NodeDescriptor(
      id: 1, style: CompactStyle(width: .points(120), height: .points(40)), text: ("A", style)
    )
    await session.commit(root: root, viewport: SIMD2(120, 40), at: 0)
    let stale = try #require(session.drainPendingSystemFontLoads().first)
    switch reset {
    case .policy:
      session.fontResolutionPolicy = .bundledOnly
      session.fontResolutionPolicy = .asyncNonBlocking
    case .locale:
      let locale = session.preferredLocale
      session.preferredLocale = "ja-JP"
      session.preferredLocale = locale
    case .catalog:
      session.systemFontCatalog = SystemFontCatalog(searchDirectories: [], useFontconfig: false)
      session.systemFontCatalog = catalog
    }
    await session.commit(root: root, viewport: SIMD2(120, 40), at: 1)
    let current = try #require(session.drainPendingSystemFontLoads().first)
    #expect(stale.request == current.request)
    #expect(stale.attempt < current.attempt)
    let face = try SFNTParser.parse(AsyncFontFixture.makeWideBlockTTF(family: "RuntimeSynthFont"))
    let generation = session.textEmitter.registryGeneration
    #expect(!session.completeSystemFontLoad(stale, face: face))
    #expect(!session.completeSystemFontLoad(stale, face: nil))
    #expect(session.textEmitter.registryGeneration == generation)
    #expect(!session.subtreeCache.emittedTextCacheByNodeID.isEmpty)
    #expect(session.completeSystemFontLoad(current, face: face))
    #expect(session.textEmitter.registryGeneration == generation + 1)
    #expect(session.subtreeCache.emittedTextCacheByNodeID.isEmpty)
  }

  @Test("Negative miss completion caches miss and prevents repeat pending requests")
  @AppActor
  func negativeMissNeverRequeues() async {
    let dir = "/tmp/serena-p28-empty-\(UInt64.random(in: 1...UInt64.max))"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let catalog = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    let session = await AppSession.start(
      width: 120, height: 40, preferNativeWebGPU: false,
      fontResolutionPolicy: .asyncNonBlocking, systemFontCatalog: catalog
    )
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(120), height: .points(40)),
      text: ("Hi", TextStyle(fontFamily: "TotallyMissingFont", fontSize: 16, color: .white))
    )

    _ = await session.commit(root: root, viewport: SIMD2(120, 40), scale: 1.0, at: 0.0)
    let reqs = session.drainPendingSystemFontLoads()
    #expect(reqs.count == 1)
    let installed = session.completeSystemFontLoad(reqs[0], face: nil)
    #expect(!installed)

    _ = await session.commit(root: root, viewport: SIMD2(120, 40), scale: 1.0, at: 0.016)
    #expect(session.drainPendingSystemFontLoads().isEmpty)
  }

  @concurrent
  private static func loadOffActor(
    request: SystemFontLoadRequest,
    catalog: SystemFontCatalog
  ) async -> SFNTFontFace? {
    catalog.resolveAndLoad(request)
  }
}

private enum AsyncFontFixture {
  static func u16(_ v: UInt16, _ o: inout [UInt8]) {
    o.append(UInt8(v >> 8))
    o.append(UInt8(v & 0xFF))
  }
  static func i16(_ v: Int16, _ o: inout [UInt8]) { u16(UInt16(bitPattern: v), &o) }
  static func u32(_ v: UInt32, _ o: inout [UInt8]) {
    o.append(UInt8((v >> 24) & 0xFF))
    o.append(UInt8((v >> 16) & 0xFF))
    o.append(UInt8((v >> 8) & 0xFF))
    o.append(UInt8(v & 0xFF))
  }

  static func assemble(_ raw: [(String, [UInt8])]) -> [UInt8] {
    let tables = raw.sorted { $0.0 < $1.0 }
    var out: [UInt8] = []
    u32(0x0001_0000, &out)
    u16(UInt16(tables.count), &out)
    u16(128, &out)
    u16(3, &out)
    u16(16, &out)
    var off = 12 + tables.count * 16
    for (t, d) in tables {
      out.append(contentsOf: t.utf8.prefix(4))
      u32(0, &out)
      u32(UInt32(off), &out)
      u32(UInt32(d.count), &out)
      off += (d.count + 3) & ~3
    }
    for (_, d) in tables {
      out.append(contentsOf: d)
      while out.count % 4 != 0 { out.append(0) }
    }
    return out
  }

  static func nameTable(family: String) -> [UInt8] {
    var storage: [UInt8] = []
    let records: [(UInt16, String)] = [(1, family), (2, "Regular")]
    var entries: [(UInt16, UInt16, UInt16)] = []
    for (id, value) in records {
      let start = storage.count
      for u in value.utf16 { u16(u, &storage) }
      entries.append((id, UInt16(start), UInt16(storage.count - start)))
    }
    var out: [UInt8] = []
    u16(0, &out)
    u16(UInt16(entries.count), &out)
    u16(UInt16(6 + entries.count * 12), &out)
    for (id, off, len) in entries {
      u16(3, &out)
      u16(1, &out)
      u16(0x0409, &out)
      u16(id, &out)
      u16(len, &out)
      u16(off, &out)
    }
    out.append(contentsOf: storage)
    return out
  }

  static func baseTables(family: String, scalar: UInt32, advance: UInt16) -> [(String, [UInt8])] {
    var head = [UInt8](repeating: 0, count: 54)
    head[1] = 1
    head[12] = 0x5F
    head[13] = 0x0F
    head[14] = 0x3C
    head[15] = 0xF5
    head[18] = 0x03
    head[19] = 0xE8
    var maxp: [UInt8] = []
    u32(0x0001_0000, &maxp)
    u16(2, &maxp)
    var hhea = [UInt8](repeating: 0, count: 36)
    hhea[1] = 1
    hhea[4] = 0x03
    hhea[5] = 0x20
    hhea[6] = 0xFF
    hhea[7] = 0x38
    hhea[35] = 2
    var hmtx: [UInt8] = []
    u16(500, &hmtx)
    i16(0, &hmtx)
    u16(advance, &hmtx)
    i16(0, &hmtx)
    var cmap: [UInt8] = []
    u16(0, &cmap)
    u16(1, &cmap)
    u16(3, &cmap)
    u16(10, &cmap)
    u32(12, &cmap)
    u16(12, &cmap)
    u16(0, &cmap)
    u32(28, &cmap)
    u32(0, &cmap)
    u32(1, &cmap)
    u32(scalar, &cmap)
    u32(scalar, &cmap)
    u32(1, &cmap)
    return [
      ("cmap", cmap), ("head", head), ("hhea", hhea),
      ("hmtx", hmtx), ("maxp", maxp), ("name", nameTable(family: family)),
    ]
  }

  static func makeWideBlockTTF(family: String) -> [UInt8] {
    var glyf: [UInt8] = []
    i16(1, &glyf)
    i16(0, &glyf)
    i16(0, &glyf)
    i16(900, &glyf)
    i16(750, &glyf)
    u16(3, &glyf)
    u16(0, &glyf)
    glyf.append(contentsOf: [1, 1, 1, 1])
    i16(0, &glyf)
    i16(900, &glyf)
    i16(0, &glyf)
    i16(-900, &glyf)
    i16(0, &glyf)
    i16(0, &glyf)
    i16(750, &glyf)
    i16(0, &glyf)
    while glyf.count % 4 != 0 { glyf.append(0) }
    var loca: [UInt8] = []
    u16(0, &loca)
    u16(0, &loca)
    u16(UInt16(glyf.count / 2), &loca)
    return assemble(
      baseTables(family: family, scalar: 0x41, advance: 1_000) + [("glyf", glyf), ("loca", loca)]
    )
  }

  static func makeSbixEmojiTTF(family: String, scalar: UInt32) -> [UInt8] {
    let png = PNGCodec.encode(
      RGBA8Framebuffer(width: 24, height: 24, clear: RGBA8Pixel(r: 20, g: 225, b: 245, a: 255))
    )
    var sbix: [UInt8] = []
    u16(1, &sbix)
    u16(1, &sbix)
    u32(1, &sbix)
    u32(12, &sbix)
    u16(32, &sbix)
    u16(72, &sbix)
    let start: UInt32 = 16
    u32(start, &sbix)
    u32(start, &sbix)
    u32(start + 8 + UInt32(png.count), &sbix)
    i16(0, &sbix)
    i16(0, &sbix)
    sbix.append(contentsOf: "png ".utf8)
    sbix.append(contentsOf: png)
    return assemble(baseTables(family: family, scalar: scalar, advance: 1_000) + [("sbix", sbix)])
  }
}
