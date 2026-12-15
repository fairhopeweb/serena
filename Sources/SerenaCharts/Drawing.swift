internal import SerenaCore
internal import SerenaLayout
internal import SerenaUI

extension Chart {
  @AppActor
  func drawAxes(_ proxy: ChartProxy, theme: Theme, in context: inout GraphicsContext) {
    let frame = proxy.plotFrame
    guard frame.width > 0, frame.height > 0 else { return }
    let color = theme.palette.foregroundMuted
    let grid = theme.palette.border
    let bottom = frame.y + frame.height
    let right = frame.x + frame.width
    for tick in x.ticks() {
      guard let dx = proxy.positionX(tick) else { continue }
      let px = frame.x + dx
      if x.grid {
        context.strokeLine(from: SIMD2(px, frame.y), to: SIMD2(px, bottom), color: grid)
      }
      if x.extent != 0 {
        let anchor: UnitPoint = dx == 0 ? .topLeading : dx == frame.width ? .topTrailing : .top
        let text = Text(x.label(tick)).font(.system(size: 11)).foregroundStyle(color)
        context.draw(text, at: SIMD2(px, bottom + 4), anchor: anchor)
      }
    }
    for tick in y.ticks() {
      guard let dy = proxy.positionY(tick) else { continue }
      let py = frame.y + dy
      if y.grid {
        context.strokeLine(from: SIMD2(frame.x, py), to: SIMD2(right, py), color: grid)
      }
      if y.extent != 0 {
        let anchor: UnitPoint =
          dy == 0 ? .topTrailing : dy == frame.height ? .bottomTrailing : .trailing
        let text = Text(y.label(tick)).font(.system(size: 11)).foregroundStyle(color)
        context.draw(text, at: SIMD2(frame.x - 6, py), anchor: anchor)
      }
    }
  }

  @AppActor
  func drawMarks(_ layout: ChartLayout, in context: inout GraphicsContext) {
    for element in layout.elements {
      switch (marks[element.index], element.shape) {
      case (.bar(let mark), .box(let rect)):
        context.fillRect(
          rect.origin, size: rect.size, color: mark.color,
          cornerRadius: max(0, min(mark.cornerRadius, min(rect.width, rect.height) / 2)))
      case (.rectangle(let mark), .box(let rect)):
        context.fillRect(rect.origin, size: rect.size, color: mark.color)
      case (.point(let mark), .dot(let center)):
        context.fillCircle(center: center, radius: mark.radius, color: mark.color)
      case (.line(let mark), .line(let start?, let end)):
        context.strokeLine(from: start, to: end, width: mark.width, color: mark.color)
      case (.area(let mark), .area(let start?, let end, let baseline)):
        fillArea(start, end, baseline: baseline, color: mark.color, in: &context)
      case (.rule(let mark), .rule(let start, let end)):
        let path = Path { $0.addLines([start, end]) }
        context.stroke(path, with: .color(mark.color), style: mark.style)
        if let label = mark.annotation {
          annotate(label, rule: mark, at: start, frame: layout.proxy.plotFrame, in: &context)
        }
      default:
        break
      }
    }
  }

  /// Split at a baseline crossing so negative values never paint overlapping triangles.
  private func fillArea(
    _ start: SIMD2<Float>, _ end: SIMD2<Float>, baseline: Float, color: Color,
    in context: inout GraphicsContext
  ) {
    let a = SIMD2(start.x, baseline)
    let b = SIMD2(end.x, baseline)
    if (start.y < baseline) != (end.y < baseline) {
      let t = (baseline - start.y) / (end.y - start.y)
      let intersection = SIMD2(start.x + t * (end.x - start.x), baseline)
      context.fillTriangle(a, start, intersection, color: color)
      context.fillTriangle(b, end, intersection, color: color)
    } else {
      context.fillTriangle(a, start, end, color: color)
      context.fillTriangle(a, end, b, color: color)
    }
  }

  @AppActor
  private func annotate(
    _ label: String, rule: RuleMark, at start: SIMD2<Float>, frame: LayoutRect,
    in context: inout GraphicsContext
  ) {
    let text = Text(label).font(.system(size: 11)).foregroundStyle(rule.color)
    if rule.vertical {
      let leading = start.x < frame.width / 2
      context.draw(
        text, at: SIMD2(start.x + (leading ? 4 : -4), 2),
        anchor: leading ? .topLeading : .topTrailing)
    } else {
      let above = start.y > frame.height / 2
      context.draw(
        text, at: SIMD2(frame.width - 4, start.y + (above ? -3 : 3)),
        anchor: above ? .bottomTrailing : .topTrailing)
    }
  }
}
