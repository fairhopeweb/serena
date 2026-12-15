import Serena
import Testing

private struct FillWidth: PreferenceKey {
  static let defaultValue: Float = 0

  static func reduce(value: inout Float, nextValue: () -> Float) {
    value = max(value, nextValue())
  }
}

private struct ProgressFill: Shape, Animatable {
  var animatableData: Float

  func path(in rect: LayoutRect) -> Path {
    Path(LayoutRect(x: rect.x, y: rect.y, width: rect.width * animatableData, height: rect.height))
  }
}

@Suite("View snapshots from an external app")
struct PreferenceSnapshotTests {
  @AppActor
  @Test("First-frame geometry paints a scaled shape without an extra commit")
  func progress() async throws {
    let transaction = AnimationTransaction(disablesAnimations: true)
    let fraction = withTransaction(transaction) {
      AnimationTransaction.current?.disablesAnimations == true ? Float(0.5) : 0
    }
    #expect(AnimationTransaction.current == nil)
    let view = ObservedSubtree(id: "progress") {
      GeometryReader { proxy in
        Box().preference(key: FillWidth.self, value: proxy.frame(in: .local).width)
      }
      .frame(width: 32, height: 8)
      .overlayPreferenceValue(FillWidth.self) { width in
        ProgressFill(animatableData: fraction)
          .fill(Color.red)
          .frame(width: width, height: 8)
      }
    }
    let image = try await SnapshotRenderer.capture(
      view: view, size: SIMD2(32, 8), scale: 2, environment: EnvironmentValues())
    try #require(image.width == 64 && image.height == 16)
    let row = image.width * 8
    #expect(image.bytes[(row + 12) * 4] > 220)
    #expect(image.bytes[(row + 52) * 4 + 3] == 0)
  }
}
