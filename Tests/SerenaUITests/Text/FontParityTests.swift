import SerenaCore
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Synchronization
import Testing

@testable import SerenaUI

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite("SwiftUI-Aligned Font API, Environment Precedence, & Async Host Wiring")
struct FontParityTests {
  init() { ensureTestGPUBackendRegistered() }

  private static func findNode(_ root: NodeDescriptor, key: String) -> NodeDescriptor? {
    if root.key == key { return root }
    for child in root.children {
      if let found = findNode(child, key: key) { return found }
    }
    return nil
  }

  @Test("EnvironmentValues (8B) and EnvironmentDependency (<= 32B) memory-layout invariants hold")
  func environmentMemoryLayoutInvariants() {
    #expect(MemoryLayout<EnvironmentValues>.size == MemoryLayout<Int>.size)
    #expect(MemoryLayout<EnvironmentDependency>.size <= 32)
  }

  @Test("Font factories, presets, fluent modifiers, and Theme resolution match SwiftUI semantics")
  func fontFactoriesAndThemeResolution() {
    let theme = Theme.light

    let titleSerifBold = Font.system(.title, design: .serif, weight: .bold)
      .resolvedTextStyle(in: theme)
    #expect(titleSerifBold.fontFamily == "serif")
    #expect(titleSerifBold.weight == .bold)
    #expect(titleSerifBold.fontSize > theme.typography.body.fontSize)

    let rounded18 = Font.system(size: 18, design: .rounded).resolvedTextStyle(in: theme)
    #expect(rounded18.fontFamily == "ui-rounded")
    #expect(rounded18.fontSize == 18)
    #expect(rounded18.weight == .regular)

    let custom16 = Font.custom("SyntheticCustom", size: 16).resolvedTextStyle(in: theme)
    #expect(custom16.fontFamily == "SyntheticCustom")
    #expect(custom16.fontSize == 16)

    let customFixed = Font.custom("SyntheticFixed", fixedSize: 20).resolvedTextStyle(in: theme)
    #expect(customFixed.fontFamily == "SyntheticFixed")
    #expect(customFixed.fontSize == 20)

    let fluent = Font.body.weight(.semiBold).width(.condensed).italic().monospaced()
      .resolvedTextStyle(in: theme)
    #expect(fluent.fontFamily == theme.typography.mono.fontFamily)
    #expect(fluent.weight == .semiBold)
    #expect(fluent.fontWidth == 85.0)
    #expect(fluent.style == .italic)

    // Semantic preset hierarchy is ordered cleanly.
    let large = Font.largeTitle.resolvedTextStyle(in: theme).fontSize
    let title = Font.title.resolvedTextStyle(in: theme).fontSize
    let title2 = Font.title2.resolvedTextStyle(in: theme).fontSize
    let title3 = Font.title3.resolvedTextStyle(in: theme).fontSize
    let body = Font.body.resolvedTextStyle(in: theme).fontSize
    let caption = Font.caption.resolvedTextStyle(in: theme).fontSize
    let caption2 = Font.caption2.resolvedTextStyle(in: theme).fontSize
    #expect(large > title && title > title2 && title2 > title3 && title3 > body)
    #expect(body > caption && caption > caption2)

    // Font.Width percentage mapping.
    #expect(Font.Width.compressed.widthPercentage == 75.0)
    #expect(Font.Width.condensed.widthPercentage == 85.0)
    #expect(Font.Width.standard.widthPercentage == 100.0)
    #expect(Font.Width.expanded.widthPercentage == 115.0)
  }

  @Test("Inherited .font, .fontDesign, .fontWidth, and .fontFamily obey inner-wins precedence")
  @AppActor
  func environmentScopingAndInnerWinsPrecedence() async throws {
    let root = VStack(alignment: .leading, spacing: 4) {
      Text("Inherited").id("t-inherited")
      Text("InnerDesign").fontDesign(.monospaced).id("t-inner-design")
      Text("InnerWidth").fontWidth(.expanded).id("t-inner-width")
      Text("CustomDirect").font(.custom("SyntheticCustom", size: 19)).id("t-custom")
      Text("ExplicitFamily").fontFamily("MyExplicitFace").id("t-family")
      Text("TitleSerif")
        .font(.system(.title, design: .serif, weight: .bold))
        .id("t-title-serif")
      VStack(alignment: .leading, spacing: 2) {
        Text("NestedContainer").id("t-nested")
      }
      .font(.system(size: 18, design: .rounded))
      .fontWidth(.compressed)
      .font(.caption)  // outer on same container -> inner .system(size: 18) wins!
      (Text("Concat ") + Text("Bold").bold())
        .fontDesign(.monospaced)
        .fontWidth(.condensed)
        .id("t-concat")
    }
    .font(.headline)
    .fontDesign(.serif)
    .fontWidth(.condensed)

    let host = await SerenaAppHost.start(root: root, width: 400, height: 300)
    let desc = host.lowerDescriptor()

    let inherited = try #require(Self.findNode(desc, key: "t-inherited")?.text?.1)
    #expect(inherited.fontFamily == "serif")
    #expect(inherited.fontWidth == 85.0)
    #expect(inherited.weight == .semiBold)

    let innerDesign = try #require(Self.findNode(desc, key: "t-inner-design")?.text?.1)
    #expect(innerDesign.fontFamily == host.environment.theme.typography.mono.fontFamily)
    #expect(innerDesign.fontWidth == 85.0)

    let innerWidth = try #require(Self.findNode(desc, key: "t-inner-width")?.text?.1)
    #expect(innerWidth.fontFamily == "serif")
    #expect(innerWidth.fontWidth == 115.0)

    let custom = try #require(Self.findNode(desc, key: "t-custom")?.text?.1)
    #expect(custom.fontFamily == "SyntheticCustom")
    #expect(custom.fontSize == 19)

    let explicitFamily = try #require(Self.findNode(desc, key: "t-family")?.text?.1)
    #expect(explicitFamily.fontFamily == "MyExplicitFace")

    let titleSerif = try #require(Self.findNode(desc, key: "t-title-serif")?.text?.1)
    #expect(titleSerif.fontFamily == "serif")
    #expect(titleSerif.weight == .bold)

    let nested = try #require(Self.findNode(desc, key: "t-nested")?.text?.1)
    #expect(nested.fontFamily == "ui-rounded")
    #expect(nested.fontSize == 18)
    #expect(nested.fontWidth == 75.0)

    let concat = try #require(Self.findNode(desc, key: "t-concat")?.text?.1)
    #expect(concat.fontFamily == host.environment.theme.typography.mono.fontFamily)
    #expect(concat.fontWidth == 85.0)
  }

  @Test("Custom fixed sizes, proportional scale and OpenType overrides reach paragraphs and runs")
  @AppActor
  func textScale() async throws {
    var theme = Theme.light
    theme.typography.mono.fontFamily = "Custom Mono"
    let font = Font.custom("My Font", size: 15)
      .features(["liga": 0, "calt": 0]).monospacedDigit()
      .variation(.init("wght"), 400).variation(.init("wght"), 450)
    let run = StyledTextRun("hello", fontSize: 11)
    let root = VStack {
      Text(styledRuns: [run]).font(font).id("zoom")
      Text(styledRuns: [run]).font(.custom("My Font", fixedSize: 15)).id("fixed")
      Text("code").font(.body.monospaced()).id("mono")
      Text("floor").font(.system(size: 20)).environment(\.textScale, -1).id("floor")
    }.environment(\.textScale, 4)
    let host = await SerenaAppHost.start(root: root, theme: theme)
    let desc = host.lowerDescriptor()
    let zoom = try #require(Self.findNode(desc, key: "zoom"))
    let style = try #require(zoom.text?.1)
    #expect(style.fontFeatures == ["liga": 0, "calt": 0, "tnum": 1])
    #expect(style.variationCoords == [.init(tag: .init("wght"), value: 450)])
    #expect(style.fontSize == 45)
    #expect(zoom.textSpans.first?.fontSize == 33)
    let fixed = try #require(Self.findNode(desc, key: "fixed"))
    #expect(fixed.text?.1.fontSize == 15)
    #expect(fixed.textSpans.first?.fontSize == 11)
    #expect(Self.findNode(desc, key: "mono")?.text?.1.fontFamily == "Custom Mono")
    #expect(Self.findNode(desc, key: "floor")?.text?.1.fontSize == 10)
  }

  @Test("Host schedules a reissued family while the prior attempt is still claimed")
  @AppActor
  func reissuedFontHasIndependentTaskOwnership() async throws {
    let host = await SerenaAppHost.start(
      root: Text("A").font(.custom("ReissuedFamily", size: 20)),
      width: 120, height: 40, preferNativeWebGPU: false,
      fontResolutionPolicy: .asyncNonBlocking,
      systemFontCatalog: SystemFontCatalog(searchDirectories: [], useFontconfig: false)
    )
    let root = host.lowerDescriptor()
    let session = host.session
    _ = session.buildCommit(root: root, viewport: SIMD2(120, 40), at: 0)
    let stale = try #require(session.drainPendingSystemFontLoads().first)
    let store = host.systemFontTaskStore
    #expect(store.claim(stale))
    #expect(!store.claim(stale))

    // Stay on the app actor until both claims have been checked, without relying on task timing.
    session.fontResolutionPolicy = .bundledOnly
    session.fontResolutionPolicy = .asyncNonBlocking
    _ = session.buildCommit(root: root, viewport: SIMD2(120, 40), at: 1)
    host.schedulePendingSystemFontLoads()
    #expect(host.activeSystemFontLoadCount == 2)
    store.finish(stale)
    #expect(host.activeSystemFontLoadCount == 1)
    store.cancelAll()
    #expect(host.activeSystemFontLoadCount == 0)
  }

  @Test("Live SerenaAppHost .asyncNonBlocking loads off-actor, marks dirty, and cancels on deinit")
  @AppActor
  func liveAppHostAsyncFontLoadAndDeinitCancellation() async throws {
    let dir = "/tmp/serena-p28-ui-\(UInt64.random(in: 1...UInt64.max))"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }

    try Data(Phase28FontFixture.makeWideTTF(family: "HostSynthCustom")).write(
      to: URL(fileURLWithPath: "\(dir)/host-synth.ttf")
    )

    let catalog = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    let wakeCount = Mutex(0)

    let root = VStack(alignment: .leading, spacing: 4) {
      Text("A")
        .font(.custom("HostSynthCustom", size: 32))
        .foregroundStyle(.white)
        .id("async-text")
    }
    .padding(8)
    .background(.black)

    let host = await SerenaAppHost.start(
      root: root,
      width: 140,
      height: 64,
      preferNativeWebGPU: false,
      fontResolutionPolicy: .asyncNonBlocking,
      systemFontCatalog: catalog
    )
    host.setOnWakeNeeded { wakeCount.withLock { $0 += 1 } }

    // Commit 1 schedules off-actor @concurrent load and immediately renders fallback.
    _ = try await host.commitAndRender(at: 0.0)
    let coldFB = await host.pipeline.framebuffer()

    // Wait briefly for the @concurrent task to resolve, install the face, and mark host dirty.
    var loaded = false
    for _ in 0..<200 {
      if host.needsCommit && catalog.cachedFace(family: "HostSynthCustom") != nil {
        loaded = true
        break
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(loaded)
    #expect(wakeCount.withLock { $0 } >= 1)

    // Commit 2 renders with the real newly loaded HostSynthCustom font!
    _ = try await host.commitAndRender(at: 0.016)
    let warmFB = await host.pipeline.framebuffer()
    #expect(warmFB != coldFB)

    // Verify deinit cancellation and zero retain cycles when host drops mid-load.
    let coldCatalog = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    weak var weakHost: SerenaAppHost<Text>?
    do {
      let ephemeral = await SerenaAppHost.start(
        root: Text("A").font(.custom("HostSynthCustom", size: 24)),
        width: 100,
        height: 40,
        preferNativeWebGPU: false,
        fontResolutionPolicy: .asyncNonBlocking,
        systemFontCatalog: coldCatalog
      )
      weakHost = ephemeral
      _ = await ephemeral.commit(at: 0.0)
    }
    #expect(weakHost == nil)
  }

  @Test("Blocker 5: Inner .font/.fontDesign/.fontFamily beat outer modifiers on containers & Text")
  @AppActor
  func innerFontAlwaysBeatsOuterFontFamilyAndFontDesign() async throws {
    let root = VStack(alignment: .leading, spacing: 4) {
      VStack {
        VStack { Text("X").id("case-1") }
          .font(.custom("Georgia", size: 16))
      }
      .fontFamily("Menlo")

      VStack {
        VStack { Text("X").id("case-2") }
          .font(.system(.title, design: .serif))
      }
      .fontFamily("Menlo")

      VStack {
        VStack { Text("X").id("case-3") }
          .font(TextStyle(fontFamily: "Georgia", fontSize: 16))
      }
      .fontFamily("Menlo")

      VStack {
        VStack { Text("X").id("case-4") }
          .font(TextStyle(fontFamily: "Georgia", fontSize: 16))
      }
      .fontDesign(.monospaced)

      Text("X").fontDesign(.serif).fontFamily("Menlo").id("case-5a")
      Text("X").font(.custom("Georgia", size: 16)).fontFamily("Menlo").id("case-5b")
      Text("X").fontFamily("Menlo").fontDesign(.serif).id("case-5c")
      VStack { Text("X").id("case-5d") }
        .font(.custom("Georgia", size: 16))
        .fontFamily("Menlo")
    }

    let host = await SerenaAppHost.start(root: root, width: 320, height: 240)
    let desc = host.lowerDescriptor()

    #expect(try #require(Self.findNode(desc, key: "case-1")?.text?.1).fontFamily == "Georgia")
    #expect(try #require(Self.findNode(desc, key: "case-2")?.text?.1).fontFamily == "serif")
    #expect(try #require(Self.findNode(desc, key: "case-3")?.text?.1).fontFamily == "Georgia")
    #expect(try #require(Self.findNode(desc, key: "case-4")?.text?.1).fontFamily == "Georgia")
    #expect(try #require(Self.findNode(desc, key: "case-5a")?.text?.1).fontFamily == "serif")
    #expect(try #require(Self.findNode(desc, key: "case-5b")?.text?.1).fontFamily == "Georgia")
    #expect(try #require(Self.findNode(desc, key: "case-5c")?.text?.1).fontFamily == "Menlo")
    #expect(try #require(Self.findNode(desc, key: "case-5d")?.text?.1).fontFamily == "Georgia")
  }

  @Test("Blocker 2 (Host): Regular-only font under .bold stabilizes without async re-commit loop")
  @AppActor
  func regularOnlyFontBoldStabilizesOnLiveAppHost() async throws {
    let dir = "/tmp/serena-p28-b2-ui-\(UInt64.random(in: 1...UInt64.max))"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }

    try Data(Phase28FontFixture.makeWideTTF(family: "HostRegOnly")).write(
      to: URL(fileURLWithPath: "\(dir)/reg-only.ttf")
    )
    let catalog = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    let wakeCount = Mutex(0)
    let root = Text("A").font(.custom("HostRegOnly", size: 24).bold())
    let host = await SerenaAppHost.start(
      root: root, width: 120, height: 48, preferNativeWebGPU: false,
      fontResolutionPolicy: .asyncNonBlocking, systemFontCatalog: catalog
    )
    host.setOnWakeNeeded { wakeCount.withLock { $0 += 1 } }

    _ = await host.commit(at: 0.0)
    for _ in 0..<200 {
      if host.needsCommit && catalog.cachedFace(family: "HostRegOnly", weight: .bold) != nil {
        break
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(host.needsCommit)
    _ = await host.commit(at: 0.016)
    let wakesAfterInstall = wakeCount.withLock { $0 }
    try await Task.sleep(for: .milliseconds(40))
    #expect(!host.needsCommit)
    #expect(wakeCount.withLock { $0 } == wakesAfterInstall)
  }
}

extension FontParityTests {
  @Test("A failed lead scalar wakes the host to resolve its suppressed script sibling")
  @AppActor
  func suppressedFallbackMissRetriesOnHost() async throws {
    let dir = "/tmp/serena-font-retry-\(UInt64.random(in: 1...UInt64.max))"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }
    try Data(Phase28FontFixture.makeWideTTF(family: "TestEmoji", scalar: 0x1F600)).write(
      to: URL(fileURLWithPath: "\(dir)/emoji.ttf")
    )
    let catalog = SystemFontCatalog(searchDirectories: [dir], useFontconfig: false)
    let host = await SerenaAppHost.start(
      root: Text("\u{1F996}\u{1F600}").font(.custom("Inter", size: 24)).id("fallback"),
      width: 140, height: 60, preferNativeWebGPU: false,
      fontResolutionPolicy: .asyncNonBlocking, systemFontCatalog: catalog
    )
    _ = try await host.commitAndRender(at: 0)
    let cold = await host.pipeline.framebuffer()
    for frame in 1...2 {
      for _ in 0..<200 where host.activeSystemFontLoadCount > 0 {
        try await Task.sleep(for: .milliseconds(5))
      }
      try #require(host.activeSystemFontLoadCount == 0)
      try #require(host.needsCommit)
      let locale = host.session.preferredLocale
      #expect(catalog.isKnownMissingFallback(forScalar: "\u{1F996}", locale: locale))
      let sibling = catalog.cachedFallbackFace(forScalar: "\u{1F600}", locale: locale)
      #expect((sibling != nil) == (frame == 2))
      _ = try await host.commitAndRender(at: Double(frame) / 60)
      #expect(host.lastCommitKind == .full)
    }
    let warm = await host.pipeline.framebuffer()
    #expect(cold != warm)
    #expect(host.activeSystemFontLoadCount == 0)
  }
}

private enum Phase28FontFixture {
  private static func u16(_ v: UInt16, _ o: inout [UInt8]) {
    o.append(UInt8(v >> 8))
    o.append(UInt8(v & 0xFF))
  }
  private static func i16(_ v: Int16, _ o: inout [UInt8]) { u16(UInt16(bitPattern: v), &o) }
  private static func u32(_ v: UInt32, _ o: inout [UInt8]) {
    o.append(UInt8((v >> 24) & 0xFF))
    o.append(UInt8((v >> 16) & 0xFF))
    o.append(UInt8((v >> 8) & 0xFF))
    o.append(UInt8(v & 0xFF))
  }

  static func makeWideTTF(family: String, scalar: UInt32 = 0x41) -> [UInt8] {
    let (glyf, loca) = makeBlockGlyph()
    let tables = [
      ("cmap", makeCmap(scalar)), ("glyf", glyf), ("head", makeHead()), ("hhea", makeHhea()),
      ("hmtx", makeHmtx()), ("loca", loca), ("maxp", makeMaxp()), ("name", makeName(family)),
    ].sorted { $0.0 < $1.0 }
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

  private static func makeHead() -> [UInt8] {
    var d = [UInt8](repeating: 0, count: 54)
    d[1] = 1
    d[12] = 0x5F
    d[13] = 0x0F
    d[14] = 0x3C
    d[15] = 0xF5
    d[18] = 0x03
    d[19] = 0xE8
    return d
  }

  private static func makeMaxp() -> [UInt8] {
    var d: [UInt8] = []
    u32(0x0001_0000, &d)
    u16(2, &d)
    return d
  }

  private static func makeHhea() -> [UInt8] {
    var d = [UInt8](repeating: 0, count: 36)
    d[1] = 1
    d[4] = 0x03
    d[5] = 0x20
    d[6] = 0xFF
    d[7] = 0x38
    d[35] = 2
    return d
  }

  private static func makeHmtx() -> [UInt8] {
    var d: [UInt8] = []
    u16(500, &d)
    i16(0, &d)
    u16(1_000, &d)
    i16(0, &d)
    return d
  }

  private static func makeCmap(_ scalar: UInt32) -> [UInt8] {
    var d: [UInt8] = []
    u16(0, &d)
    u16(1, &d)
    u16(3, &d)
    u16(10, &d)
    u32(12, &d)
    u16(12, &d)
    u16(0, &d)
    u32(28, &d)
    u32(0, &d)
    u32(1, &d)
    u32(scalar, &d)
    u32(scalar, &d)
    u32(1, &d)
    return d
  }

  private static func makeBlockGlyph() -> ([UInt8], [UInt8]) {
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
    return (glyf, loca)
  }

  private static func makeName(_ family: String) -> [UInt8] {
    var storage: [UInt8] = []
    var entries: [(UInt16, UInt16, UInt16)] = []
    for (id, value) in [(UInt16(1), family), (UInt16(2), "Regular")] {
      let start = storage.count
      for u in value.utf16 { u16(u, &storage) }
      entries.append((id, UInt16(start), UInt16(storage.count - start)))
    }
    var name: [UInt8] = []
    u16(0, &name)
    u16(UInt16(entries.count), &name)
    u16(UInt16(6 + entries.count * 12), &name)
    for (id, off, len) in entries {
      u16(3, &name)
      u16(1, &name)
      u16(0x0409, &name)
      u16(id, &name)
      u16(len, &name)
      u16(off, &name)
    }
    name.append(contentsOf: storage)
    return name
  }
}
