import Observation
import SerenaA11y
import SerenaCore
import SerenaHostSPI
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

private enum TestSpaceKey: Hashable, Sendable {
  case outer
  case inner
}

@AppActor
@Observable
private final class Phase22ThemeModel {
  var theme: Theme = .light
  var tint: Color? = nil
}

@AppActor
private final class ProxyCapture {
  var localRect: LayoutRect?
  var globalRect: LayoutRect?
  var namedStringRect: LayoutRect?
  var namedTypedRect: LayoutRect?
  var safeInsets: EdgeInsets?
  var observedNamedRects: [LayoutRect] = []
}

private struct CoordinateSpaceProbeView: View {
  let capture: ProxyCapture

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Box()
        .frame(width: 20, height: 10)
      HStack(alignment: .top, spacing: 0) {
        Box().frame(width: 15, height: 10)
        VStack(alignment: .leading, spacing: 0) {
          Box().frame(width: 10, height: 8)
          GeometryReader { proxy in
            capture.localRect = proxy.frame(in: .local)
            capture.globalRect = proxy.frame(in: .global)
            capture.namedStringRect = proxy.frame(in: .named("outer-card"))
            capture.namedTypedRect = proxy.frame(in: .named(TestSpaceKey.inner))
            capture.safeInsets = proxy.safeAreaInsets
            return Box().frame(width: 40, height: 20).id("geo-inner-box")
          }
          .frame(width: 60, height: 30)
          .onGeometryChange(for: LayoutRect.self) { proxy in
            proxy.frame(in: .named("outer-card"))
          } action: { _, next in
            capture.observedNamedRects.append(next)
          }
          .id("geo-target")
        }
        .padding(.leading, 12)
        .coordinateSpace(name: TestSpaceKey.inner)
      }
      .padding(top: 6, leading: 10, bottom: 0, trailing: 0)
      .coordinateSpace(name: "outer-card")
    }
    .padding(top: 20, leading: 30, bottom: 0, trailing: 0)
    .environment(\.safeAreaInsets, EdgeInsets(top: 8, leading: 4, bottom: 12, trailing: 6))
  }
}

private struct DynamicThemeShapeStyleView: View {
  let model: Phase22ThemeModel

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ObservedSubtree(id: "semantic-styles") {
        VStack(alignment: .leading, spacing: 4) {
          Text("Primary").foregroundStyle(.primary).id("fg-primary")
          Text("Secondary").foregroundStyle(.secondary).id("fg-secondary")
          Text("Tertiary").foregroundStyle(.tertiary).id("fg-tertiary")
          Text("Accent").foregroundStyle(.accentColor).id("fg-accent")
          Text("Tinted").foregroundStyle(.tint).id("fg-tint")
          Box()
            .frame(width: 40, height: 20)
            .background(.secondary)
            .id("bg-secondary")
          Box()
            .frame(width: 40, height: 20)
            .background(.background)
            .id("bg-canvas")
        }
      }
    }
    .tint(model.tint)
    .preferredTheme(model.theme)
  }
}

private func findDescriptor(_ root: NodeDescriptor, key: String) -> NodeDescriptor? {
  if root.key == key { return root }
  for child in root.children {
    if let match = findDescriptor(child, key: key) { return match }
  }
  return nil
}

@Suite("Phase 22 Wave 22B: Alignment, Geometry, ShapeStyle, Stacks, & Barriers")
struct Phase22SwiftUIParityTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Alignment, UnitPoint, Axis.Set, Edge.Set, and CoordinateSpace value semantics")
  func valueTypesAndPresets() {
    #expect(Alignment.topLeading == Alignment(horizontal: .leading, vertical: .top))
    #expect(Alignment.bottomTrailing == Alignment(horizontal: .trailing, vertical: .bottom))
    #expect(
      Alignment.leadingFirstTextBaseline
        == Alignment(horizontal: .leading, vertical: .firstTextBaseline)
    )
    #expect(
      Alignment.centerFirstTextBaseline
        == Alignment(horizontal: .center, vertical: .firstTextBaseline)
    )
    #expect(
      Alignment.trailingFirstTextBaseline
        == Alignment(horizontal: .trailing, vertical: .firstTextBaseline)
    )

    #expect(UnitPoint.zero == UnitPoint(x: 0, y: 0))
    #expect(UnitPoint.center == UnitPoint(x: 0.5, y: 0.5))
    #expect(UnitPoint.bottomTrailing == UnitPoint(x: 1, y: 1))
    #expect(UnitPoint(x: .nan, y: .infinity) == .zero)

    let bothAxes: Axis.Set = [.horizontal, .vertical]
    #expect(bothAxes.contains(.horizontal) && bothAxes.contains(.vertical))
    #expect(Edge.Set.all == [.horizontal, .vertical])
    #expect(Edge.Set(.leading) == .leading)

    let strSpace = CoordinateSpace.named("scroll")
    let genericStrSpace: CoordinateSpace = CoordinateSpace.named("scroll" as String)
    #expect(strSpace == genericStrSpace)
    #expect(CoordinateSpace.local.isLocal && !CoordinateSpace.local.isGlobal)
    #expect(CoordinateSpace.global.isGlobal && !CoordinateSpace.global.isLocal)
    #expect(CoordinateSpace.named(TestSpaceKey.outer) != CoordinateSpace.named(TestSpaceKey.inner))
  }

  @Test("GeometryProxy.frame(in: .local/.global/.named) and .onGeometryChange(GeometryProxy)")
  @AppActor
  func geometryProxyCoordinateSpacesAndOnGeometryChange() async throws {
    let capture = ProxyCapture()
    let host = await SerenaAppHost.start(
      root: CoordinateSpaceProbeView(capture: capture),
      width: 400,
      height: 300
    )
    _ = await host.commit(at: 0.0)
    _ = await host.commit(at: 0.016)
    _ = await host.commit(at: 0.032)

    let global = try #require(capture.globalRect)
    let local = try #require(capture.localRect)
    let inOuter = try #require(capture.namedStringRect)
    let inInner = try #require(capture.namedTypedRect)

    #expect(local == LayoutRect(x: 0, y: 0, width: 60, height: 30))
    // Outer padding (30, 20) + Box(h:10) -> outer-card at (30, 30)
    // outer-card padding (10, 6) + Box(w:15) -> inner space at (55, 36)
    // inner padding (leading: 12) + Box(h:8) -> geo-target at (67, 44)
    #expect(abs(global.x - 67) < 0.5 && abs(global.y - 44) < 0.5)
    #expect(abs(inOuter.x - 37) < 0.5 && abs(inOuter.y - 14) < 0.5)
    #expect(abs(inInner.x - 12) < 0.5 && abs(inInner.y - 8) < 0.5)
    #expect(capture.safeInsets == EdgeInsets(top: 8, leading: 4, bottom: 12, trailing: 6))

    let observed = try #require(capture.observedNamedRects.first)
    #expect(abs(observed.x - 37) < 0.5 && abs(observed.y - 14) < 0.5)
    #expect(abs(observed.width - 60) < 0.5 && abs(observed.height - 30) < 0.5)
  }

  @Test("Color as View & ShapeStyle, semantic styles adapt live to Theme/tint, & Gradients")
  @AppActor
  func colorShapeStyleDynamicThemeAndGradients() async throws {
    let model = Phase22ThemeModel()
    let host = await SerenaAppHost.start(
      root: DynamicThemeShapeStyleView(model: model),
      width: 300,
      height: 240,
      theme: .light
    )
    _ = await host.commit(at: 0.0)
    let lightDesc = host.lowerDescriptor()
    #expect(
      findDescriptor(lightDesc, key: "fg-primary")?.text?.1.color == Theme.light.palette.foreground)
    #expect(
      findDescriptor(lightDesc, key: "fg-secondary")?.text?.1.color
        == Theme.light.palette.foregroundMuted
    )
    #expect(
      findDescriptor(lightDesc, key: "fg-tertiary")?.text?.1.color
        == Theme.light.palette.foregroundSubtle
    )
    #expect(
      findDescriptor(lightDesc, key: "fg-accent")?.text?.1.color == Theme.light.palette.accent)
    #expect(
      findDescriptor(lightDesc, key: "bg-secondary")?.visual.background
        == Theme.light.palette.foregroundMuted
    )
    #expect(
      findDescriptor(lightDesc, key: "bg-canvas")?.visual.background == Theme.light.palette.canvas
    )

    // Switch theme to dark & set explicit tint -> ObservedSubtree re-resolves all semantic styles.
    model.theme = .dark
    model.tint = .orange
    _ = await host.commit(at: 0.016)
    let darkDesc = host.lowerDescriptor()
    #expect(
      findDescriptor(darkDesc, key: "fg-primary")?.text?.1.color == Theme.dark.palette.foreground)
    #expect(
      findDescriptor(darkDesc, key: "fg-secondary")?.text?.1.color
        == Theme.dark.palette.foregroundMuted
    )
    #expect(findDescriptor(darkDesc, key: "fg-tint")?.text?.1.color == Color.orange)
    #expect(findDescriptor(darkDesc, key: "fg-accent")?.text?.1.color == Color.orange)
    #expect(
      findDescriptor(darkDesc, key: "bg-canvas")?.visual.background == Theme.dark.palette.canvas
    )
  }

  @Test("Color, LinearGradient, and RadialGradient lower as both View & ShapeStyle")
  @AppActor
  func colorAndGradientsAsViewAndShapeStyle() async throws {
    let reversedLinear = LinearGradient(
      colors: [.red, .blue],
      startPoint: .bottom,
      endPoint: .top
    )
    let emptyLinear = LinearGradient(colors: [], startPoint: .top, endPoint: .bottom)
    let radial = RadialGradient(
      colors: [.yellow, .purple],
      center: .center,
      startRadius: 2,
      endRadius: 40
    )
    #expect(AnyShapeStyle(Color.red) == AnyShapeStyle(Color.red))
    #expect(AnyShapeStyle(Color.red) != AnyShapeStyle(Color.blue))

    let mediaRoot = VStack(alignment: .leading, spacing: 4) {
      Color.red.frame(width: 50, height: 20).id("color-fixed")
      Color.green.id("color-flex")
      reversedLinear.frame(width: 60, height: 20).id("linear-view")
      emptyLinear.frame(width: 40, height: 10).id("empty-linear")
      radial.frame(width: 60, height: 20).id("radial-view")
      Box().frame(width: 50, height: 20).background(reversedLinear).id("linear-bg")
      Box().frame(width: 50, height: 20).background(radial).id("radial-bg")
    }
    .frame(width: 200, height: 180)
    let mediaHost = await SerenaAppHost.start(root: mediaRoot, width: 200, height: 180)
    _ = await mediaHost.commit(at: 0.0)
    let mDesc = mediaHost.lowerDescriptor()
    #expect(findDescriptor(mDesc, key: "color-fixed")?.visual.background == .red)
    #expect(mediaHost.layoutRect(forKey: "color-fixed")?.size == SIMD2(50, 20))
    let flexRect = try #require(mediaHost.layoutRect(forKey: "color-flex"))
    #expect(flexRect.width == 200 && flexRect.height > 40)
    let expectedLinear: NodeGradient = .linear(
      stops: [
        GradientStop(color: .red, location: 0),
        GradientStop(color: .blue, location: 1),
      ],
      start: SIMD2(0.5, 1.0),
      end: SIMD2(0.5, 0.0)
    )
    let expectedRadial: NodeGradient = .radialStops(
      stops: [
        GradientStop(color: .yellow, location: 0),
        GradientStop(color: .purple, location: 1),
      ],
      center: SIMD2(0.5, 0.5),
      startRadius: 2,
      endRadius: 40
    )
    #expect(findDescriptor(mDesc, key: "linear-view")?.visual.gradient == expectedLinear)
    #expect(
      findDescriptor(mDesc, key: "empty-linear")?.visual.gradient
        == .linear(stops: [], start: SIMD2(0.5, 0.0), end: SIMD2(0.5, 1.0))
    )
    #expect(findDescriptor(mDesc, key: "radial-view")?.visual.gradient == expectedRadial)
    #expect(findDescriptor(mDesc, key: "linear-bg")?.visual.gradient == expectedLinear)
    #expect(findDescriptor(mDesc, key: "radial-bg")?.visual.gradient == expectedRadial)
  }

  @Test("VStack/HStack/ZStack alignment (including ZStack .bottomTrailing) & auto-orient Divider")
  @AppActor
  func stacksAlignmentAndAutoOrientingDivider() async throws {
    let root = VStack(alignment: .leading, spacing: 8) {
      ZStack(alignment: .bottomTrailing) {
        Box().frame(width: 200, height: 100).background(.blue).id("z-base")
        Box().frame(width: 40, height: 20).background(.red).id("z-badge")
      }
      .id("z-stack")

      HStack(alignment: .bottom, spacing: 8) {
        Box().frame(width: 30, height: 40).id("h-tall")
        Divider().id("h-divider")
        Box().frame(width: 30, height: 10).id("h-short")
        Divider(orientation: .horizontal).frame(width: 20).id("h-divider-override")
      }
      .frame(width: 200, height: 40)

      VStack(alignment: .trailing, spacing: 4) {
        Box().frame(width: 50, height: 12).id("v-trailing-child")
        Divider().id("v-divider")
      }
      .frame(width: 200)
    }

    let host = await SerenaAppHost.start(root: root, width: 300, height: 240)
    _ = await host.commit(at: 0.0)

    let zBase = try #require(host.layoutRect(forKey: "z-base"))
    let zBadge = try #require(host.layoutRect(forKey: "z-badge"))
    #expect(abs(zBadge.x - (zBase.x + 160)) < 0.5)
    #expect(abs(zBadge.y - (zBase.y + 80)) < 0.5)
    #expect(abs(zBadge.width - 40) < 0.5 && abs(zBadge.height - 20) < 0.5)

    let hShort = try #require(host.layoutRect(forKey: "h-short"))
    let hTall = try #require(host.layoutRect(forKey: "h-tall"))
    #expect(abs(hShort.y - (hTall.y + 30)) < 0.5)

    let hDivider = try #require(host.layoutRect(forKey: "h-divider"))
    #expect(abs(hDivider.width - 1) < 0.5 && abs(hDivider.height - 40) < 0.5)

    let hOverride = try #require(host.layoutRect(forKey: "h-divider-override"))
    #expect(abs(hOverride.width - 20) < 0.5 && abs(hOverride.height - 1) < 0.5)

    let vTrailing = try #require(host.layoutRect(forKey: "v-trailing-child"))
    #expect(abs(vTrailing.x - 150) < 0.5)
    let vDivider = try #require(host.layoutRect(forKey: "v-divider"))
    #expect(abs(vDivider.width - 200) < 0.5 && abs(vDivider.height - 1) < 0.5)
  }

  @Test("StyledView order barriers produce concentric boxes and 50-modifier chains stay flat")
  @AppActor
  func styledViewOrderBarriersAndFiftyModifierChain() async throws {
    let root = VStack(alignment: .leading, spacing: 12) {
      // Concentric bands: inner red (padding 8) inside outer blue (padding 12).
      Text("Hi")
        .padding(8)
        .background(.red)
        .id("band-inner")
        .padding(12)
        .background(.blue)
        .id("band-outer")

      // Padding AFTER background -> padding sits OUTSIDE red box.
      Text("Order")
        .background(.red)
        .id("bg-then-pad-inner")
        .padding(10)
        .id("bg-then-pad-outer")

      // Padding BEFORE background -> padding sits INSIDE red box (one node).
      Text("Order")
        .padding(10)
        .background(.red)
        .id("pad-then-bg")
    }

    let host = await SerenaAppHost.start(root: root, width: 320, height: 240)
    _ = try await host.commitAndRender(at: 0.0)
    let desc = host.lowerDescriptor()

    let outerBand = try #require(host.layoutRect(forKey: "band-outer"))
    let innerBand = try #require(host.layoutRect(forKey: "band-inner"))
    #expect(abs(outerBand.width - (innerBand.width + 24)) < 0.5)
    #expect(abs(outerBand.height - (innerBand.height + 24)) < 0.5)
    #expect(abs(innerBand.x - (outerBand.x + 12)) < 0.5)
    #expect(abs(innerBand.y - (outerBand.y + 12)) < 0.5)
    #expect(findDescriptor(desc, key: "band-outer")?.visual.background == .blue)
    #expect(findDescriptor(desc, key: "band-inner")?.visual.background == .red)

    let bgThenPadInner = try #require(host.layoutRect(forKey: "bg-then-pad-inner"))
    let bgThenPadOuter = try #require(host.layoutRect(forKey: "bg-then-pad-outer"))
    let padThenBg = try #require(host.layoutRect(forKey: "pad-then-bg"))
    #expect(abs(bgThenPadOuter.width - (bgThenPadInner.width + 20)) < 0.5)
    #expect(abs(bgThenPadInner.x - (bgThenPadOuter.x + 10)) < 0.5)
    #expect(abs(padThenBg.width - bgThenPadOuter.width) < 0.5)
    #expect(findDescriptor(desc, key: "pad-then-bg")?.children.isEmpty == true)
    #expect(findDescriptor(desc, key: "pad-then-bg")?.visual.background == .red)
  }

  @Test("50-modifier chained view keeps concrete StyledView type and layouts cleanly")
  @AppActor
  func fiftyModifierChainStaysFlatStyledView() async throws {
    let chained: StyledView = Text("50")
      .padding(2)
      .background(.red)
      .cornerRadius(4)
      .border(.white, width: 1)
      .opacity(0.95)
      .shadow(radius: 2, x: 0, y: 1)
      .font(Theme.light.typography.body)
      .fontWeight(.medium)
      .bold(false)
      .italic(false)
      .underline(false)
      .strikethrough(false)
      .multilineTextAlignment(.center)
      .lineLimit(2)
      .foregroundStyle(.white)
      .blur(radius: 0)
      .offset(x: 1, y: 1)
      .allowsHitTesting(true)
      .contentShape(Rectangle())
      .clipToBounds(false)
      .zIndex(1)
      .focusable(true)
      .disabled(false)
      .margin(0)
      .accessibilityLabel("Fifty")
      .accessibilityValue("50")
      .accessibilityHint("Chained")
      .accessibilityAddTraits(.isButton)
      .accessibilityHidden(false)
      .accessibilityIdentifier("chain-50-a11y")
      .onHover { _ in }
      .onTapGesture {}
      .padding(3)
      .background(.blue)
      .cornerRadius(6)
      .border(.black, width: 1)
      .opacity(0.98)
      .zIndex(2)
      .padding(4)
      .background(.green)
      .cornerRadius(8)
      .opacity(1.0)
      .padding(2)
      .background(.purple)
      .cornerRadius(10)
      .frame(minWidth: 40, minHeight: 30)
      .flexShrink(0)
      .layoutPriority(1)
      .fixedSize(horizontal: false, vertical: false)
      .id("chain-50")
    #expect(type(of: chained) == StyledView.self)
    let chainHost = await SerenaAppHost.start(root: chained, width: 320, height: 240)
    _ = await chainHost.commit(at: 0.0)
    let chainRect = try #require(chainHost.layoutRect(forKey: "chain-50"))
    #expect(chainRect.width >= 40 && chainRect.height >= 30)
  }
}
