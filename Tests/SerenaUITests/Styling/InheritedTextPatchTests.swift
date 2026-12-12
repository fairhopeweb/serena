import SerenaCore
import SerenaLayout
import SerenaRuntime
import SerenaText
import Testing

@testable import SerenaUI

@Suite("Inherited text patch scoping")
struct InheritedTextPatchTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Masked merges preserve unrelated keys, isolate copies and replay explicit nils")
  @AppActor
  func mergeAndReset() throws {
    let base = Box().font(.title).fontFamily("Inner").fontWidth(.expanded)
      .foregroundStyle(.red).lineLimit(2).bold().italic().fontSize(23).stylePatch
    let overlay = Box().font(nil).fontDesign(nil).lineLimit(nil).italic(false).stylePatch
    let recorder = EnvironmentAccessRecorder()
    recorder.pushSubtree()
    var merged = EnvironmentValues.$activeRecorder.withValue(recorder) {
      base.merged(with: overlay)
    }
    #expect(recorder.popSubtree().isEmpty)
    #expect(base.textEnvironment.semanticFont == .title)
    #expect(base.textEnvironment.lineLimit == 2)
    #expect(base.textEnvironment.isItalic == true)
    #expect(merged.textEnvironment.semanticFont == nil)
    #expect(merged.textEnvironment.lineLimit == nil)
    #expect(merged.textEnvironment.isItalic == false)
    #expect(merged.textEnvironment.fontWidth == .expanded)
    #expect(merged.fontSize == 23)

    let reset = StylePatch(assigned: [.foregroundStyle, .fontWidth, .fontFamily, .isBold])
    merged.formMerge(with: StylePatch().merged(with: reset))
    var env = EnvironmentValues()
    env.font = Theme.light.typography.body
    env.fontDesign = .rounded
    env.fontFamily = "Outer"
    env.fontWidth = .compressed
    env.isBold = true
    env.lineLimit = 5
    env.foregroundStyle = AnyShapeStyle(Color.blue)
    env.baselineOffset = 7
    var shadowed: [EnvironmentKeyID] = []
    let overrides = StyledView.captureEnvironmentOverrides(
      from: merged, disablesSubtree: false, hasCornerEnv: false, into: &env, shadowed: &shadowed
    )
    #expect(env.font == nil)
    #expect(env.fontDesign == nil)
    #expect(env.fontFamily == nil)
    #expect(env.fontWidth == nil)
    #expect(env.isBold == nil)
    #expect(env.lineLimit == nil)
    #expect(env.foregroundStyle == nil)
    #expect(env.baselineOffset == 7)
    #expect(shadowed.contains(.font))
    #expect(shadowed.contains(.semanticFont))
    #expect(!shadowed.contains(.fontWeight))

    merged.formMerge(with: base)
    var replay = EnvironmentValues()
    replay.lineLimit = 9
    replay.baselineOffset = 11
    overrides.apply(to: &replay)
    #expect(replay.lineLimit == nil)
    #expect(replay.isItalic == false)
    #expect(replay.baselineOffset == 11)
    let direct = try #require(StyledView.stripTextEnvironmentFields(from: merged))
    #expect(direct.assigned == [.fontSize])
    #expect(direct.fontSize == 23)
    #expect(direct.textEnvironment == EnvironmentValues())
  }

  @Test("Palette, explicit face and decorations share the masked merge path")
  @AppActor
  func paletteAndDecorations() throws {
    let face = Theme.light.typography.headline
    let view = Box().font(face).underline().strikethrough().multilineTextAlignment(.center)
      .truncationMode(.middle).minimumScaleFactor(0.7).baselineOffset(4)
      .foregroundStyle(Color.red, Color.blue, Color.white)
    let styled = try #require(view as? StyledView)
    let patch = StylePatch().merged(with: styled.stylePatch)
    var env = EnvironmentValues()
    env.semanticFont = .title
    env.fontFamily = "Outer"
    env.fontDesign = .serif
    var shadowed: [EnvironmentKeyID] = []
    _ = StyledView.captureEnvironmentOverrides(
      from: patch, disablesSubtree: false, hasCornerEnv: false, into: &env, shadowed: &shadowed
    )
    #expect(env.font == face)
    #expect(env.semanticFont == nil)
    #expect(env.fontFamily == nil)
    #expect(env.fontDesign == nil)
    #expect(env.isUnderlined == true)
    #expect(env.isStrikethrough == true)
    #expect(env.multilineTextAlignment == .center)
    #expect(env.truncationMode == .middle)
    #expect(env.minimumScaleFactor == 0.7)
    #expect(env.baselineOffset == 4)
    #expect(env.foregroundStyle == AnyShapeStyle(Color.red))
    #expect(env.secondaryForegroundStyle == AnyShapeStyle(Color.blue))
    #expect(env.tertiaryForegroundStyle == AnyShapeStyle(Color.white))
    _ = StyledView.captureEnvironmentOverrides(
      from: Box().foregroundStyle(.black).stylePatch, disablesSubtree: false,
      hasCornerEnv: false, into: &env, shadowed: &shadowed
    )
    #expect(env.secondaryForegroundStyle == nil)
    #expect(env.tertiaryForegroundStyle == nil)
  }

  @Test("Inner resets and weight override survive a padding and background order barrier")
  @AppActor
  func barrierPrecedence() async throws {
    let root = VStack {
      Text("Probe").id("probe")
    }
    .font(nil)
    .fontWeight(.medium)
    .lineLimit(nil)
    .foregroundStyle(.red)
    .padding(4)
    .background(.black)
    .padding(8)
    .font(.system(size: 42))
    .bold()
    .lineLimit(1)
    .foregroundStyle(.blue)
    .id("outer")
    #expect(root.isLayerBarrier)
    let host = await SerenaAppHost.start(root: root, width: 200, height: 100)
    let desc = host.lowerDescriptor()
    #expect(desc.style.padding == .all(8))
    let inner = try #require(desc.children.first)
    #expect(inner.style.padding == .all(4))
    let style = try #require(inner.children.first?.text?.1)
    #expect(style.fontSize == Theme.light.typography.body.fontSize)
    #expect(style.maxLines == Theme.light.typography.body.maxLines)
    #expect(style.weight == .medium)
    #expect(style.color == .red)
  }
}
