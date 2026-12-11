package import SerenaCore
public import SerenaUI

/// Theme-derived perceptual OKLab color palette for Mermaid diagram nodes, slices, and tracks.
internal struct MermaidDiagramPalette {
  let accents: [Color]
  let fills: [Color]
  let edgeStroke: Color
  let groupFill: Color
  let groupBorder: Color
  let textPrimary: Color
  let textMuted: Color
  let cardBackground: Color
  let cardBorder: Color

  init(theme: Theme) {
    let dark = theme.colorScheme == .dark
    let lAccent = dark ? 0.72 : 0.52
    let lFill = dark ? 0.24 : 0.93
    let coords: [(Double, Double)] = [
      (-0.02, -0.17),
      (-0.14, 0.09),
      (0.08, 0.14),
      (0.16, -0.06),
      (-0.11, -0.08),
      (0.17, 0.08),
    ]
    self.accents = coords.map { Palette.oklab(l: lAccent, a: $0.0, b: $0.1) }
    self.fills = coords.map { Palette.oklab(l: lFill, a: $0.0 * 0.35, b: $0.1 * 0.35) }
    self.edgeStroke = theme.palette.foregroundMuted
    self.groupFill = theme.palette.surfaceSubtle.opacity(0.65)
    self.groupBorder = theme.palette.borderStrong
    self.textPrimary = theme.palette.foreground
    self.textMuted = theme.palette.foregroundMuted
    self.cardBackground = theme.palette.surface
    self.cardBorder = theme.palette.border
  }

  func accent(_ index: Int) -> Color {
    accents[abs(index) % accents.count]
  }

  func fill(_ index: Int) -> Color {
    fills[abs(index) % fills.count]
  }
}

/// Declarative streaming-safe Mermaid diagram renderer backed by `SerenaUI.Canvas`, `Path`, and
/// theme-derived OKLab palettes.
public struct MermaidDiagramView: View {
  package let diagram: MermaidDiagram
  package let maxWidth: Float
  package let provenance: SourceProvenance
  @Environment(\.theme) private var theme

  public init(
    _ source: String,
    maxWidth: Float = 720,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.diagram = MermaidParser.parse(source)
    self.maxWidth = maxWidth
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public init(
    diagram: MermaidDiagram,
    maxWidth: Float = 720,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.diagram = diagram
    self.maxWidth = maxWidth
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public var body: some View {
    let scene = MermaidLayout.layout(diagram, maxWidth: maxWidth)
    let palette = MermaidDiagramPalette(theme: theme)
    let label = accessibilityDescription

    VStack(alignment: .leading, spacing: theme.spacing.xs) {
      if scene.isEmpty {
        Text("Mermaid \(diagram.kind.displayName) diagram")
          .font(Font.caption)
          .foregroundStyle(theme.palette.foregroundMuted)
          .padding(theme.spacing.sm)
      } else {
        Canvas { ctx, _ in
          MermaidCanvasRenderer.draw(
            scene: scene,
            palette: palette,
            in: &ctx,
            drawText: { context, text, point, anchor in
              context.draw(text, at: point, anchor: anchor)
            }
          )
        }
        .frame(width: max(scene.width, 120), height: max(scene.height, 64))
      }
    }
    .padding(theme.spacing.sm)
    .background(palette.cardBackground)
    .border(palette.cardBorder, width: 1)
    .cornerRadius(theme.radii.md)
    .accessibilityAddTraits(.isImage)
    .accessibilityLabel(label)
  }

  private var accessibilityDescription: String {
    if let title = diagram.title, !title.isEmpty {
      return "Mermaid \(diagram.kind.displayName) diagram: \(title)"
    }
    return "Mermaid \(diagram.kind.displayName) diagram"
  }
}

/// Immediate-mode `GraphicsContext` renderer for a laid-out `MermaidScene`.
internal enum MermaidCanvasRenderer {
  typealias TextDrawer = (inout GraphicsContext, Text, SIMD2<Float>, UnitPoint) -> Void

  static func draw(
    scene: MermaidScene,
    palette: MermaidDiagramPalette,
    in ctx: inout GraphicsContext,
    drawText: TextDrawer
  ) {
    drawGroups(scene.groups, palette: palette, in: &ctx, drawText: drawText)
    drawLifelines(scene.lifelines, palette: palette, in: &ctx)
    drawEdges(scene.edges, palette: palette, in: &ctx, drawText: drawText)
    drawNodes(scene.nodes, palette: palette, in: &ctx, drawText: drawText)
    drawPieSlices(scene.slices, palette: palette, in: &ctx)
    drawGanttBars(scene.bars, palette: palette, in: &ctx)
    drawLabels(scene.labels, palette: palette, in: &ctx, drawText: drawText)
  }

  private static func styledText(
    _ content: String,
    size: Float,
    color: Color,
    bold: Bool = false,
    mono: Bool = false
  ) -> Text {
    let base = Font.system(size: size, design: mono ? .monospaced : .default)
    let font = bold ? base.bold() : base
    return Text(content).font(font).foregroundStyle(color)
  }

  private static func drawGroups(
    _ groups: [MermaidLayoutGroup],
    palette: MermaidDiagramPalette,
    in ctx: inout GraphicsContext,
    drawText: TextDrawer
  ) {
    for group in groups {
      let origin = SIMD2(group.rect.x, group.rect.y)
      let size = SIMD2(group.rect.width, group.rect.height)
      ctx.fillRect(origin, size: size, color: palette.groupFill, cornerRadius: 8)
      ctx.strokeRect(origin, size: size, color: palette.groupBorder, lineWidth: 1, cornerRadius: 8)
      let titleText = styledText(group.title, size: 11, color: palette.textMuted, bold: true)
      drawText(&ctx, titleText, SIMD2(group.rect.x + 10, group.rect.y + 6), .topLeading)
    }
  }

  private static func drawLifelines(
    _ lifelines: [MermaidLifeline],
    palette: MermaidDiagramPalette,
    in ctx: inout GraphicsContext
  ) {
    for line in lifelines {
      strokeDashedSegment(
        from: SIMD2(line.x, line.topY),
        to: SIMD2(line.x, line.bottomY),
        dashLength: 5,
        gapLength: 4,
        width: 1.2,
        color: palette.groupBorder,
        in: &ctx
      )
    }
  }

  private static func drawEdges(
    _ edges: [MermaidLayoutEdge],
    palette: MermaidDiagramPalette,
    in ctx: inout GraphicsContext,
    drawText: TextDrawer
  ) {
    for edge in edges {
      guard edge.points.count >= 2 else { continue }
      let width: Float = edge.style == .thick ? 2.6 : 1.4
      for i in 0..<(edge.points.count - 1) {
        let a = edge.points[i]
        let b = edge.points[i + 1]
        if edge.style == .dotted {
          strokeDashedSegment(
            from: a,
            to: b,
            dashLength: 5,
            gapLength: 4,
            width: width,
            color: palette.edgeStroke,
            in: &ctx
          )
        } else {
          ctx.strokeLine(from: a, to: b, width: width, color: palette.edgeStroke)
        }
      }
      if edge.hasArrow {
        let tip = edge.points[edge.points.count - 1]
        let prev = edge.points[edge.points.count - 2]
        drawArrowhead(from: prev, tip: tip, color: palette.edgeStroke, in: &ctx)
      }
      if let label = edge.label, let pos = edge.labelPosition {
        let badgeW = max(Float(label.count) * 6.0 + 10, 24)
        ctx.fillRect(
          SIMD2(pos.x - badgeW * 0.5, pos.y - 8),
          size: SIMD2(badgeW, 16),
          color: palette.cardBackground.opacity(0.92),
          cornerRadius: 4
        )
        drawText(&ctx, styledText(label, size: 10.5, color: palette.textMuted), pos, .center)
      }
    }
  }

  private static func drawNodes(
    _ nodes: [MermaidLayoutNode],
    palette: MermaidDiagramPalette,
    in ctx: inout GraphicsContext,
    drawText: TextDrawer
  ) {
    for node in nodes {
      let fill = palette.fill(node.colorIndex)
      let stroke = palette.accent(node.colorIndex)
      let r = node.rect
      let center = MermaidLayoutGeometry.center(of: r)
      drawNodeShape(node.shape, rect: r, center: center, fill: fill, stroke: stroke, in: &ctx)

      if node.shape == .classBox || node.shape == .entityBox {
        drawStructuredBoxText(
          node: node,
          palette: palette,
          border: stroke,
          in: &ctx,
          drawText: drawText
        )
      } else if !node.label.isEmpty && node.shape != .gitCommit {
        let isStrong = node.shape == .mindmapRoot || node.shape == .timelinePeriod
        let labelText = styledText(
          node.label, size: 11.5, color: palette.textPrimary, bold: isStrong)
        drawText(&ctx, labelText, center, .center)
      }
    }
  }

  private static func drawNodeShape(
    _ shape: MermaidNodeShape,
    rect r: MermaidRect,
    center: SIMD2<Float>,
    fill: Color,
    stroke: Color,
    in ctx: inout GraphicsContext
  ) {
    let origin = SIMD2(r.x, r.y)
    let size = SIMD2(r.width, r.height)
    switch shape {
    case .stateStart:
      ctx.fillCircle(center: center, radius: min(r.width, r.height) * 0.45, color: stroke)
    case .stateEnd:
      let outer = min(r.width, r.height) * 0.48
      ctx.strokeCircle(center: center, radius: outer, color: stroke, lineWidth: 2)
      ctx.fillCircle(center: center, radius: outer * 0.58, color: stroke)
    case .circle, .gitCommit:
      let rad = min(r.width, r.height) * 0.48
      ctx.fillCircle(center: center, radius: rad, color: shape == .gitCommit ? stroke : fill)
      ctx.strokeCircle(center: center, radius: rad, color: stroke, lineWidth: 1.6)
    case .stadium:
      ctx.fillCapsule(origin: origin, size: size, color: fill)
      ctx.strokeRect(
        origin, size: size, color: stroke, lineWidth: 1.5, cornerRadius: r.height * 0.5)
    case .diamond:
      var path = Path()
      path.move(to: SIMD2(center.x, r.y))
      path.addLine(to: SIMD2(r.x + r.width, center.y))
      path.addLine(to: SIMD2(center.x, r.y + r.height))
      path.addLine(to: SIMD2(r.x, center.y))
      path.closeSubpath()
      ctx.fill(path, with: .color(fill))
      ctx.stroke(path, with: .color(stroke), lineWidth: 1.5)
    case .hexagon:
      let inset = min(r.width * 0.16, 16)
      var path = Path()
      path.move(to: SIMD2(r.x + inset, r.y))
      path.addLine(to: SIMD2(r.x + r.width - inset, r.y))
      path.addLine(to: SIMD2(r.x + r.width, center.y))
      path.addLine(to: SIMD2(r.x + r.width - inset, r.y + r.height))
      path.addLine(to: SIMD2(r.x + inset, r.y + r.height))
      path.addLine(to: SIMD2(r.x, center.y))
      path.closeSubpath()
      ctx.fill(path, with: .color(fill))
      ctx.stroke(path, with: .color(stroke), lineWidth: 1.5)
    case .cylinder:
      ctx.fillRect(origin, size: size, color: fill, cornerRadius: 8)
      ctx.strokeRect(origin, size: size, color: stroke, lineWidth: 1.5, cornerRadius: 8)
      ctx.strokeLine(
        from: SIMD2(r.x + 2, r.y + 8),
        to: SIMD2(r.x + r.width - 2, r.y + 8),
        width: 1.2,
        color: stroke
      )
    default:
      let isRound = shape == .rounded || shape == .mindmapRoot || shape == .mindmapNode
      let radius: Float = isRound ? 10 : 5
      ctx.fillRect(origin, size: size, color: fill, cornerRadius: radius)
      ctx.strokeRect(origin, size: size, color: stroke, lineWidth: 1.5, cornerRadius: radius)
    }
  }

  private static func drawStructuredBoxText(
    node: MermaidLayoutNode,
    palette: MermaidDiagramPalette,
    border: Color,
    in ctx: inout GraphicsContext,
    drawText: TextDrawer
  ) {
    let r = node.rect
    let headerText = styledText(node.label, size: 11.5, color: palette.textPrimary, bold: true)
    drawText(&ctx, headerText, SIMD2(r.x + r.width * 0.5, r.y + 15), .center)
    let dividerY = r.y + 28
    ctx.strokeLine(
      from: SIMD2(r.x, dividerY),
      to: SIMD2(r.x + r.width, dividerY),
      width: 1,
      color: border.opacity(0.6)
    )
    var my = dividerY + 8
    for member in node.members {
      let text = styledText(member, size: 10.5, color: palette.textMuted, mono: true)
      drawText(&ctx, text, SIMD2(r.x + 10, my), .topLeading)
      my += 16
    }
  }
}

extension MermaidCanvasRenderer {
  private static func drawPieSlices(
    _ slices: [MermaidPieSlice],
    palette: MermaidDiagramPalette,
    in ctx: inout GraphicsContext
  ) {
    for slice in slices {
      var wedge = Path()
      wedge.move(to: slice.center)
      wedge.addArc(
        center: slice.center,
        radius: slice.radius,
        startAngle: .radians(Double(slice.startAngle)),
        endAngle: .radians(Double(slice.endAngle)),
        clockwise: false
      )
      wedge.closeSubpath()
      ctx.fill(wedge, with: .color(palette.accent(slice.colorIndex)))
      ctx.stroke(wedge, with: .color(palette.cardBackground), lineWidth: 1.5)
    }
  }

  private static func drawGanttBars(
    _ bars: [MermaidGanttBar],
    palette: MermaidDiagramPalette,
    in ctx: inout GraphicsContext
  ) {
    for bar in bars {
      let color: Color =
        bar.isCritical
        ? palette.accent(5)
        : (bar.isDone ? palette.accent(1).opacity(0.6) : palette.accent(bar.colorIndex))
      let r = bar.rect
      if bar.isMilestone {
        let c = MermaidLayoutGeometry.center(of: r)
        let rad = min(r.width, r.height) * 0.5
        var diamond = Path()
        diamond.move(to: SIMD2(c.x, c.y - rad))
        diamond.addLine(to: SIMD2(c.x + rad, c.y))
        diamond.addLine(to: SIMD2(c.x, c.y + rad))
        diamond.addLine(to: SIMD2(c.x - rad, c.y))
        diamond.closeSubpath()
        ctx.fill(diamond, with: .color(color))
      } else {
        ctx.fillRect(SIMD2(r.x, r.y), size: SIMD2(r.width, r.height), color: color, cornerRadius: 4)
      }
    }
  }

  private static func drawLabels(
    _ labels: [MermaidLayoutLabel],
    palette: MermaidDiagramPalette,
    in ctx: inout GraphicsContext,
    drawText: TextDrawer
  ) {
    for item in labels {
      if let swatchIdx = item.swatchColorIndex {
        ctx.fillRect(
          SIMD2(item.position.x - 14, item.position.y - 5),
          size: SIMD2(10, 10),
          color: palette.accent(swatchIdx),
          cornerRadius: 2
        )
      }
      let color = item.isMuted ? palette.textMuted : palette.textPrimary
      let text = styledText(item.text, size: item.fontSize, color: color, bold: item.isBold)
      let anchor: UnitPoint = item.centered ? .center : .leading
      drawText(&ctx, text, item.position, anchor)
    }
  }

  private static func drawArrowhead(
    from start: SIMD2<Float>,
    tip: SIMD2<Float>,
    color: Color,
    in ctx: inout GraphicsContext
  ) {
    let dx = tip.x - start.x
    let dy = tip.y - start.y
    let len = (dx * dx + dy * dy).squareRoot()
    guard len > 1e-3 else { return }
    let ux = dx / len
    let uy = dy / len
    let size: Float = 7.5
    let wing: Float = 4.0
    let base = SIMD2(tip.x - ux * size, tip.y - uy * size)
    let left = SIMD2(base.x - uy * wing, base.y + ux * wing)
    let right = SIMD2(base.x + uy * wing, base.y - ux * wing)
    ctx.fillTriangle(tip, left, right, color: color)
  }

  private static func strokeDashedSegment(
    from start: SIMD2<Float>,
    to end: SIMD2<Float>,
    dashLength: Float,
    gapLength: Float,
    width: Float,
    color: Color,
    in ctx: inout GraphicsContext
  ) {
    let dx = end.x - start.x
    let dy = end.y - start.y
    let dist = (dx * dx + dy * dy).squareRoot()
    guard dist > 1e-3 else { return }
    let ux = dx / dist
    let uy = dy / dist
    var t: Float = 0
    let step = max(dashLength + gapLength, 2)
    while t < dist {
      let tEnd = min(t + dashLength, dist)
      let p0 = SIMD2(start.x + ux * t, start.y + uy * t)
      let p1 = SIMD2(start.x + ux * tEnd, start.y + uy * tEnd)
      ctx.strokeLine(from: p0, to: p1, width: width, color: color)
      t += step
    }
  }
}
