/// Window-point geometry shared by the scene encoder and the native foreground compositor.
/// A glass region supplies a live backdrop. An input region routes hits to Serena.
package struct FrontChromeRegion: BitwiseCopyable, Sendable, Equatable {
  package let rect: LayoutRect
  package let clip: LayoutRect
  package let radius: Float
  package let opacity: Float
  package let glass: Bool
  package let input: Bool

  package init(
    rect: LayoutRect, clip: LayoutRect, radius: Float, opacity: Float,
    glass: Bool, input: Bool
  ) {
    self.rect = rect
    self.clip = clip
    self.radius = radius
    self.opacity = opacity
    self.glass = glass
    self.input = input
  }
}
