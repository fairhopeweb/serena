internal import SerenaCore
internal import SerenaLayout
public import SerenaUI

/// A plot with explicit domains, consistently aligned axes and navigable mark descriptions.
///
/// Give adjacent charts the same horizontal domain and vertical axis extent to align
/// their plots. Use ``chartXSelection(_:color:)`` with a shared binding to scrub them together.
public struct Chart: View {
  let title: String
  let x: ChartAxis
  let y: ChartAxis
  let marks: [ChartMark]
  @Environment(\.theme) private var theme

  public init(_ title: String, x: ChartAxis, y: ChartAxis, @ChartBuilder content: () -> [ChartMark])
  {
    self.title = title
    self.x = x
    self.y = y
    marks = content()
  }

  public var body: some View {
    chartOverlay { _ in EmptyView() }
  }

  /// Adds an overlay filling the complete chart including its axes. The proxy's
  /// `plotFrame` identifies the data region in these same local coordinates.
  @AppActor
  public func chartOverlay<Overlay: View>(
    @ViewBuilder content: @escaping @AppActor (ChartProxy) -> Overlay
  ) -> some View {
    GeometryReader { geometry in
      let size = geometry.size
      let proxy = ChartProxy(x: x, y: y, size: size)
      let plot = proxy.plotFrame
      let layout = ChartLayout(proxy: proxy, marks: marks)
      Canvas { context, _ in
        drawAxes(proxy, theme: theme, in: &context)
      }
      .frame(width: size.x, height: size.y)
      .position(.absolute, insets: .init(top: 0, left: 0))
      .accessibilityHidden(true)
      .allowsHitTesting(false)
      Canvas { context, _ in
        drawMarks(layout, in: &context)
      }
      .frame(width: plot.width, height: plot.height)
      .position(.absolute, insets: .init(top: plot.y, left: plot.x))
      .clipped()
      .accessibilityHidden(true)
      .allowsHitTesting(false)
      accessibilityMarks(layout)
      content(proxy)
        .frame(width: size.x, height: size.y)
        .position(.absolute, insets: .init(top: 0, left: 0))
    }
    .clipped()
    .accessibilityRole(.group)
    .accessibilityLabel(title)
  }
}
