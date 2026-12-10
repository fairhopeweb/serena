private import SerenaA11y
public import SerenaCore
public import SerenaLayout
private import SerenaText
public import SerenaUI

/// Single 2D numeric datum plotted in `LineChart`, `AreaChart`, `BarChart`, or `Sparkline`.
@frozen
public struct ChartPoint: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let x: Double
  public let y: Double

  @inlinable
  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }

  /// Whether both `x` and `y` are finite IEEE-754 numbers.
  @inlinable
  public var isFinite: Bool { x.isFinite && y.isFinite }
}

/// Named data series rendered by `LineChart`, `AreaChart`, and `BarChart`.
public struct ChartSeries: Identifiable, Sendable, Equatable {
  public let id: String
  public let name: String
  public let points: [ChartPoint]
  public let color: Color?

  public init(
    id: String,
    name: String,
    points: [ChartPoint],
    color: Color? = nil
  ) {
    self.id = id
    self.name = name
    self.points = points
    self.color = color
  }

  public init(
    id: String,
    name: String,
    values: [Double],
    color: Color? = nil
  ) {
    self.id = id
    self.name = name
    self.points = values.enumerated().map { ChartPoint(x: Double($0.offset), y: $0.element) }
    self.color = color
  }
}

/// Sanitized finite domain/range bounding box for chart projection.
@frozen
public struct ChartBounds: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let minX: Double
  public let maxX: Double
  public let minY: Double
  public let maxY: Double
  public let isEmpty: Bool

  public static let empty = ChartBounds(minX: 0, maxX: 1, minY: 0, maxY: 1, isEmpty: true)

  public init(minX: Double, maxX: Double, minY: Double, maxY: Double, isEmpty: Bool = false) {
    self.minX = minX
    self.maxX = maxX
    self.minY = minY
    self.maxY = maxY
    self.isEmpty = isEmpty
  }
}

/// Pure, defensive chart bounds calculation, finite projection, and OKLab series color mapping.
public enum ChartGeometry {
  /// Computes sanitized finite `ChartBounds` across all finite points in `series`.
  ///
  /// Filters `NaN`/`±Inf`, safely handles empty datasets, and expands constant or single-point
  /// domains so projection never divides by zero.
  public static func computeBounds(
    series: [ChartSeries],
    includeZeroY: Bool = false
  ) -> ChartBounds {
    var minX = Double.greatestFiniteMagnitude
    var maxX = -Double.greatestFiniteMagnitude
    var minY = Double.greatestFiniteMagnitude
    var maxY = -Double.greatestFiniteMagnitude
    var found = false

    for s in series {
      for pt in s.points where pt.isFinite {
        minX = min(minX, pt.x)
        maxX = max(maxX, pt.x)
        minY = min(minY, pt.y)
        maxY = max(maxY, pt.y)
        found = true
      }
    }
    guard found else { return .empty }
    if includeZeroY {
      minY = min(minY, 0.0)
      maxY = max(maxY, 0.0)
    }
    if abs(maxX - minX) < 1e-12 {
      minX -= 0.5
      maxX += 0.5
    }
    if abs(maxY - minY) < 1e-12 {
      let pad = abs(minY) > 1e-6 ? abs(minY) * 0.1 : 1.0
      minY -= pad
      maxY += pad
    }
    return ChartBounds(minX: minX, maxX: maxX, minY: minY, maxY: maxY, isEmpty: false)
  }

  /// Projects a finite `ChartPoint` into logical canvas coordinates inside `plotRect`.
  public static func project(
    _ point: ChartPoint,
    bounds: ChartBounds,
    plotRect: LayoutRect
  ) -> SIMD2<Float> {
    guard point.isFinite, !bounds.isEmpty, plotRect.width > 0, plotRect.height > 0 else {
      return SIMD2(plotRect.x, plotRect.y + plotRect.height)
    }
    let dx = max(bounds.maxX - bounds.minX, 1e-12)
    let dy = max(bounds.maxY - bounds.minY, 1e-12)
    let tx = (point.x - bounds.minX) / dx
    let ty = (point.y - bounds.minY) / dy
    let px = plotRect.x + Float(tx) * plotRect.width
    let py = plotRect.y + plotRect.height - Float(ty) * plotRect.height
    return SIMD2(px.isFinite ? px : plotRect.x, py.isFinite ? py : plotRect.y)
  }

  /// Brand-free perceptual OKLab series color derived from `theme.colorScheme`.
  public static func seriesColor(at index: Int, theme: Theme) -> Color {
    let dark = theme.colorScheme == .dark
    let l = dark ? 0.72 : 0.52
    let palette: [(Double, Double)] = [
      (-0.02, -0.18),
      (-0.14, 0.09),
      (0.14, 0.11),
      (0.16, -0.09),
      (-0.12, -0.08),
      (0.06, 0.15),
    ]
    let pair = palette[abs(index) % palette.count]
    return Palette.oklab(l: l, a: pair.0, b: pair.1)
  }

  internal static func drawGridlines(
    in ctx: inout GraphicsContext,
    plotRect: LayoutRect,
    color: Color,
    rows: Int = 4
  ) {
    let count = max(rows, 1)
    for i in 0...count {
      let y = plotRect.y + plotRect.height * Float(i) / Float(count)
      ctx.strokeLine(
        from: SIMD2(plotRect.x, y),
        to: SIMD2(plotRect.x + plotRect.width, y),
        width: 1,
        color: color
      )
    }
  }
}

/// Shared axis/legend container chrome for `LineChart`, `AreaChart`, and `BarChart`.
internal struct ChartFrame<Plot: View>: View {
  let title: String?
  let series: [ChartSeries]
  let bounds: ChartBounds
  let showAxes: Bool
  let showLegend: Bool
  let plot: Plot
  @Environment(\.theme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: theme.spacing.xs) {
      if let title, !title.isEmpty {
        Text(title).font(theme.typography.callout).fontWeight(.semiBold)
      }
      if showAxes && !bounds.isEmpty {
        HStack(alignment: .center, spacing: theme.spacing.xs) {
          Text("max \(NumberFieldMath.format(bounds.maxY, precision: 1))")
            .font(theme.typography.caption)
            .foregroundStyle(theme.palette.foregroundSubtle)
          Spacer()
          Text("min \(NumberFieldMath.format(bounds.minY, precision: 1))")
            .font(theme.typography.caption)
            .foregroundStyle(theme.palette.foregroundSubtle)
        }
      }
      plot
      if showLegend && !series.isEmpty {
        HStack(alignment: .center, spacing: theme.spacing.md) {
          ForEach(Array(series.enumerated()), id: \.element.id) { pair in
            let color =
              pair.element.color ?? ChartGeometry.seriesColor(at: pair.offset, theme: theme)
            HStack(alignment: .center, spacing: 4) {
              Box().frame(width: 10, height: 10).background(color).cornerRadius(2)
              Text(pair.element.name)
                .font(theme.typography.caption)
                .foregroundStyle(theme.palette.foregroundMuted)
            }
          }
        }
      }
    }
    .padding(theme.spacing.sm)
    .background(theme.palette.surface)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)
  }
}

/// Multi-series polyline chart rendered directly via `SerenaUI.Canvas` and `Path`.
public struct LineChart: View {
  public let series: [ChartSeries]
  public let title: String?
  public let width: Float
  public let height: Float
  public let strokeWidth: Float
  public let showGridlines: Bool
  public let showAxes: Bool
  public let showLegend: Bool
  public let showMarkers: Bool
  public let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    series: [ChartSeries],
    title: String? = nil,
    width: Float = 320,
    height: Float = 160,
    strokeWidth: Float = 2,
    showGridlines: Bool = true,
    showAxes: Bool = true,
    showLegend: Bool = true,
    showMarkers: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.series = series
    self.title = title
    self.width = width.isFinite ? max(width, 40) : 320
    self.height = height.isFinite ? max(height, 40) : 160
    self.strokeWidth = strokeWidth.isFinite ? max(strokeWidth, 1) : 2
    self.showGridlines = showGridlines
    self.showAxes = showAxes
    self.showLegend = showLegend
    self.showMarkers = showMarkers
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let bounds = ChartGeometry.computeBounds(series: series)
    let chartSeries = series
    let activeTheme = theme
    let grid = showGridlines
    let markers = showMarkers
    let lineW = strokeWidth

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
        for (idx, s) in chartSeries.enumerated() {
          let finitePts = s.points.filter(\.isFinite)
          guard !finitePts.isEmpty else { continue }
          let color = s.color ?? ChartGeometry.seriesColor(at: idx, theme: activeTheme)
          let projected = finitePts.map {
            ChartGeometry.project($0, bounds: bounds, plotRect: plotRect)
          }
          if projected.count >= 2 {
            var path = Path()
            path.addLines(projected)
            ctx.stroke(path, with: .color(color), lineWidth: lineW)
          }
          if markers || projected.count == 1 {
            for pt in projected {
              ctx.fillCircle(center: pt, radius: max(lineW * 1.4, 2.5), color: color)
            }
          }
        }
      }
      .frame(width: width, height: height)
      .role(.image)
      .accessibilityLabel(title ?? "Line Chart")
    )
  }
}

/// Multi-series filled area chart rendered via `SerenaUI.Canvas` and `Path`.
public struct AreaChart: View {
  public let series: [ChartSeries]
  public let title: String?
  public let width: Float
  public let height: Float
  public let fillOpacity: Double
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
    fillOpacity: Double = 0.28,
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
    self.fillOpacity = fillOpacity.isFinite ? min(max(fillOpacity, 0.05), 1.0) : 0.28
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
    let alpha = fillOpacity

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
        let baselineY = ChartGeometry.project(
          ChartPoint(x: bounds.minX, y: max(bounds.minY, 0.0)), bounds: bounds, plotRect: plotRect
        ).y
        for (idx, s) in chartSeries.enumerated() {
          let finitePts = s.points.filter(\.isFinite)
          guard !finitePts.isEmpty else { continue }
          let color = s.color ?? ChartGeometry.seriesColor(at: idx, theme: activeTheme)
          let projected = finitePts.map {
            ChartGeometry.project($0, bounds: bounds, plotRect: plotRect)
          }
          if projected.count >= 2 {
            var area = Path()
            area.move(to: SIMD2(projected[0].x, baselineY))
            for pt in projected { area.addLine(to: pt) }
            area.addLine(to: SIMD2(projected[projected.count - 1].x, baselineY))
            area.closeSubpath()
            ctx.fill(area, with: .color(color.opacity(alpha)))
            var stroke = Path()
            stroke.addLines(projected)
            ctx.stroke(stroke, with: .color(color), lineWidth: 2)
          } else if let first = projected.first {
            ctx.fillCircle(center: first, radius: 3, color: color)
          }
        }
      }
      .frame(width: width, height: height)
      .role(.image)
      .accessibilityLabel(title ?? "Area Chart")
    )
  }
}
