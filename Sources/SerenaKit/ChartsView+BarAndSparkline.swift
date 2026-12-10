private import SerenaA11y
public import SerenaCore
private import SerenaLayout
public import SerenaUI

/// Multi-series grouped vertical bar chart rendered via `SerenaUI.Canvas`.
public struct BarChart: View {
  public let series: [ChartSeries]
  public let title: String?
  public let width: Float
  public let height: Float
  public let showGridlines: Bool
  public let showAxes: Bool
  public let showLegend: Bool
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    series: [ChartSeries],
    title: String? = nil,
    width: Float = 320,
    height: Float = 160,
    showGridlines: Bool = true,
    showAxes: Bool = true,
    showLegend: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.series = series
    self.title = title
    self.width = width.isFinite ? max(width, 40) : 320
    self.height = height.isFinite ? max(height, 40) : 160
    self.showGridlines = showGridlines
    self.showAxes = showAxes
    self.showLegend = showLegend
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let bounds = ChartGeometry.computeBounds(series: series, includeZeroY: true)
    let chartSeries = series
    let activeTheme = theme
    let grid = showGridlines

    ChartFrame(
      title: title,
      series: series,
      bounds: bounds,
      showAxes: showAxes,
      showLegend: showLegend,
      plot: Canvas { ctx, size in
        let pad: Float = 8
        let plotRect = LayoutRect(
          x: pad, y: pad, width: max(size.x - pad * 2, 1), height: max(size.y - pad * 2, 1)
        )
        if grid {
          ChartGeometry.drawGridlines(
            in: &ctx, plotRect: plotRect, color: activeTheme.palette.border.opacity(0.4)
          )
        }
        guard !bounds.isEmpty else { return }
        let maxPoints = chartSeries.map { $0.points.count }.max() ?? 0
        guard maxPoints > 0 else { return }
        let groupW = plotRect.width / Float(maxPoints)
        let innerGap: Float = 2
        let seriesCount = max(chartSeries.count, 1)
        let barW = max((groupW * 0.78 - innerGap * Float(seriesCount - 1)) / Float(seriesCount), 2)
        let zeroY = ChartGeometry.project(
          ChartPoint(x: bounds.minX, y: 0.0), bounds: bounds, plotRect: plotRect
        ).y

        for (sIdx, s) in chartSeries.enumerated() {
          let color = s.color ?? ChartGeometry.seriesColor(at: sIdx, theme: activeTheme)
          for (pIdx, pt) in s.points.enumerated() where pt.isFinite {
            let groupX = plotRect.x + Float(pIdx) * groupW + groupW * 0.11
            let x = groupX + Float(sIdx) * (barW + innerGap)
            let yVal = ChartGeometry.project(pt, bounds: bounds, plotRect: plotRect).y
            let top = min(yVal, zeroY)
            let barH = max(abs(zeroY - yVal), 1)
            ctx.fillRect(
              SIMD2(x, top), size: SIMD2(barW, barH), color: color, cornerRadius: 2
            )
          }
        }
      }
      .frame(width: width, height: height)
      .role(.image)
      .accessibilityLabel(title ?? "Bar Chart")
    )
  }
}

/// Compact inline single-series sparkline rendered in a single zero-child `Canvas`.
public struct Sparkline: View {
  public let values: [Double]
  public let color: Color?
  public let width: Float
  public let height: Float
  public let lineWidth: Float
  public let fillArea: Bool
  public let showLastPoint: Bool
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    values: [Double],
    color: Color? = nil,
    width: Float = 96,
    height: Float = 28,
    lineWidth: Float = 1.75,
    fillArea: Bool = true,
    showLastPoint: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.values = values
    self.color = color
    self.width = width.isFinite ? max(width, 16) : 96
    self.height = height.isFinite ? max(height, 10) : 28
    self.lineWidth = lineWidth.isFinite ? max(lineWidth, 1) : 1.75
    self.fillArea = fillArea
    self.showLastPoint = showLastPoint
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let series = ChartSeries(id: "spark", name: "Sparkline", values: values, color: color)
    let bounds = ChartGeometry.computeBounds(series: [series])
    let strokeColor = color ?? theme.palette.accent
    let lineW = lineWidth
    let shouldFill = fillArea
    let showDot = showLastPoint

    Canvas { ctx, size in
      guard !bounds.isEmpty else { return }
      let pad: Float = 3
      let plotRect = LayoutRect(
        x: pad, y: pad, width: max(size.x - pad * 2, 1), height: max(size.y - pad * 2, 1)
      )
      let pts = series.points.filter(\.isFinite).map {
        ChartGeometry.project($0, bounds: bounds, plotRect: plotRect)
      }
      guard !pts.isEmpty else { return }
      if pts.count >= 2 {
        if shouldFill {
          var area = Path()
          area.move(to: SIMD2(pts[0].x, plotRect.y + plotRect.height))
          for p in pts { area.addLine(to: p) }
          area.addLine(to: SIMD2(pts[pts.count - 1].x, plotRect.y + plotRect.height))
          area.closeSubpath()
          ctx.fill(area, with: .color(strokeColor.opacity(0.2)))
        }
        var path = Path()
        path.addLines(pts)
        ctx.stroke(path, with: .color(strokeColor), lineWidth: lineW)
      }
      if showDot, let last = pts.last {
        ctx.fillCircle(center: last, radius: max(lineW * 1.3, 2.2), color: strokeColor)
      }
    }
    .frame(width: width, height: height)
    .role(.image)
    .accessibilityLabel("Sparkline")
  }
}
