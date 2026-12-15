internal import SerenaCore
internal import SerenaLayout
internal import SerenaUI

extension Chart {
  /// Describe visible data samples and crossings between offscreen samples.
  /// These nodes never capture pointer events or enter keyboard tab order.
  @AppActor
  func accessibilityMarks(_ layout: ChartLayout) -> some View {
    ForEach(layout.elements, id: \.index) { element in
      if let rect = element.bounds {
        let frame = layout.proxy.plotFrame
        let width = max(1, rect.width)
        let height = max(1, rect.height)
        Rectangle().fill(Color.clear)
          .frame(width: width, height: height)
          .position(
            .absolute,
            insets: .init(
              top: frame.y + min(rect.y, max(0, frame.height - height)),
              left: frame.x + min(rect.x, max(0, frame.width - width)))
          )
          .accessibilityRole(.text)
          .accessibilityLabel(description(of: element, in: layout.proxy))
          .allowsHitTesting(false)
      }
    }
  }

  @AppActor
  private func description(of element: ChartLayout.Element, in proxy: ChartProxy) -> String {
    let mark = marks[element.index]
    func fields(_ items: String...) -> String {
      items.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    if let segment = element.segment {
      let xSpan = x.span(segment.start.x, segment.end.x, length: proxy.plotFrame.width)
      let ySpan = y.span(
        segment.start.y, segment.end.y, length: proxy.plotFrame.height,
        inverted: proxy.y.bandCount == nil)
      switch mark {
      case .line(let line): return fields("Line", line.series, xSpan, ySpan)
      case .area(let area): return fields("Area", area.series, xSpan, ySpan)
      default: break
      }
    }
    switch mark {
    case .bar(let bar):
      switch bar.dimension {
      case .vertical(let key, let end, let amount):
        let date = end.map { x.label(key) + " – " + x.label($0) } ?? x.label(key)
        return fields("Bar", bar.series, date, y.label(.number(amount)))
      case .horizontal(let key, let amount):
        return fields("Bar", bar.series, y.label(.category(key)), x.label(.number(amount)))
      case .interval(let start, let end, let key):
        return fields(
          "Interval", bar.series, y.label(.category(key)), x.label(start) + " – " + x.label(end))
      }
    case .area(let area):
      return fields("Area", area.series, x.label(area.x), y.label(.number(area.y)))
    case .line(let line):
      return fields("Line", line.series, x.label(line.x), y.label(line.y))
    case .point(let point):
      return fields("Point", point.series, x.label(point.x), y.label(point.y))
    case .rectangle(let rect):
      let yRange = rect.y.map { y.label($0.0) + " – " + y.label($0.1) }
      return fields("Range", x.label(rect.start) + " – " + x.label(rect.end), yRange ?? "")
    case .rule(let rule):
      let axis = rule.vertical ? x : y
      return fields("Rule", rule.annotation ?? "", axis.label(rule.coordinate))
    }
  }
}

extension ChartAxis {
  @AppActor
  fileprivate func span(
    _ first: Float, _ last: Float, length: Float, inverted: Bool = false
  ) -> String {
    func format(_ position: Float) -> String {
      let fraction = Double(position) / Double(length)
      guard let coordinate = scale.coordinate(at: inverted ? 1 - fraction : fraction)
      else { return "" }
      return label(coordinate)
    }
    let start = format(first)
    let end = format(last)
    return start == end ? start : start + " – " + end
  }
}
