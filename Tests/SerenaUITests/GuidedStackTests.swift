import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRuntime
import SerenaUI
import Testing

@Suite("Stack placement with explicit alignment guides")
struct GuidedStackTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("HStack keeps minimum spacing and logical trailing alignment", arguments: [false, true])
  @AppActor
  func horizontalPlacement(rtl: Bool) async throws {
    let root = VStack {
      HStack(alignment: .top, minimumSpacing: 4) {
        Box().frame(width: 10, height: 10).alignmentGuide(.top) { _ in 0 }.id("spread-a")
        Box().frame(width: 10, height: 10).id("spread-b")
      }
      .frame(width: 100, height: 10)
      HStack(alignment: .top, spacing: 4, contentAlignment: .trailing) {
        Box().frame(width: 10, height: 10).alignmentGuide(.top) { _ in 0 }.id("end-a")
        Box().frame(width: 10, height: 10).id("end-b")
      }
      .frame(width: 100, height: 10)
    }
    .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)

    let host = await SerenaAppHost.start(root: root, width: 100, height: 20)
    _ = await host.commit(at: 0)
    #expect(host.layoutRect(forKey: "spread-a")?.x == (rtl ? 90 : 0))
    #expect(host.layoutRect(forKey: "spread-b")?.x == (rtl ? 0 : 90))
    #expect(host.layoutRect(forKey: "end-a")?.x == (rtl ? 14 : 76))
    #expect(host.layoutRect(forKey: "end-b")?.x == (rtl ? 0 : 90))
  }

  @Test("VStack keeps minimum spacing and bottom alignment", arguments: [false, true])
  @AppActor
  func verticalPlacement(rtl: Bool) async throws {
    let root = HStack {
      VStack(alignment: .leading, minimumSpacing: 4) {
        Box().frame(width: 10, height: 10).alignmentGuide(.leading) { _ in 0 }.id("spread-a")
        Box().frame(width: 10, height: 10).id("spread-b")
      }
      .frame(width: 10, height: 100)
      VStack(alignment: .leading, spacing: 4, contentAlignment: .bottom) {
        Box().frame(width: 10, height: 10).alignmentGuide(.leading) { _ in 0 }.id("end-a")
        Box().frame(width: 10, height: 10).id("end-b")
      }
      .frame(width: 10, height: 100)
    }
    .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)

    let host = await SerenaAppHost.start(root: root, width: 20, height: 100)
    _ = await host.commit(at: 0)
    #expect(host.layoutRect(forKey: "spread-a")?.y == 0)
    #expect(host.layoutRect(forKey: "spread-b")?.y == 90)
    #expect(host.layoutRect(forKey: "end-a")?.y == 76)
    #expect(host.layoutRect(forKey: "end-b")?.y == 90)
  }

  @Test("HStack centers the group and honors child alignment and fill")
  @AppActor
  func horizontalOverrides() async throws {
    let root = HStack(alignment: .top, spacing: 4, contentAlignment: .center) {
      Box().frame(width: 10, height: 10).alignmentGuide(.top) { _ in -4 }.id("guided")
      Box().frame(width: 10, height: 10).id("peer")
      Box().frame(width: 10, height: 10).stackAlignment(vertical: .bottom).id("end")
      Box().frame(width: 10).fillCrossAxis().id("fill")
    }
    .frame(width: 100, height: 40)

    let host = await SerenaAppHost.start(root: root, width: 100, height: 40)
    _ = await host.commit(at: 0)
    #expect(host.layoutRect(forKey: "guided")?.x == 24)
    #expect(host.layoutRect(forKey: "guided")?.y == 4)
    #expect(host.layoutRect(forKey: "peer")?.y == 0)
    #expect(host.layoutRect(forKey: "end")?.y == 30)
    #expect(host.layoutRect(forKey: "fill")?.height == 40)
  }

  @Test(
    "VStack mirrors child alignment without changing main-axis placement", arguments: [false, true])
  @AppActor
  func verticalOverrides(rtl: Bool) async throws {
    let root = VStack(alignment: .leading, spacing: 4, contentAlignment: .center) {
      Box().frame(width: 10, height: 10).alignmentGuide(.leading) { _ in -4 }.id("guided")
      Box().frame(width: 10, height: 10).id("peer")
      Box().frame(width: 10, height: 10).stackAlignment(horizontal: .trailing).id("end")
      Box().frame(height: 10).fillCrossAxis().id("fill")
    }
    .frame(width: 40, height: 100)
    .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)

    let host = await SerenaAppHost.start(root: root, width: 40, height: 100)
    _ = await host.commit(at: 0)
    #expect(host.layoutRect(forKey: "guided")?.y == 24)
    #expect(host.layoutRect(forKey: "guided")?.x == (rtl ? 26 : 4))
    #expect(host.layoutRect(forKey: "peer")?.x == (rtl ? 30 : 0))
    #expect(host.layoutRect(forKey: "end")?.x == (rtl ? 0 : 30))
    #expect(host.layoutRect(forKey: "fill")?.width == 40)
  }
}
