import Serena

enum FeedLink: String, CaseIterable {
  case ada = "hub://people/ada"
  case report = "hub://reports/activity"

  var title: String {
    switch self {
    case .ada: "Ada Lovelace"
    case .report: "Activity report · Review hourly totals and singular labels"
    }
  }

  var detail: String {
    switch self {
    case .ada: "Ada Lovelace · Reviewer"
    case .report: "Activity report · Report.swift · Three checks passed"
    }
  }
}

struct HoverTip: Equatable {
  let link: FeedLink
  let rect: LayoutRect
  let truncated: Bool
}

struct FeedHint: View {
  let model: ReferenceFeed
  @Environment(\.theme) private var theme

  var body: some View {
    let hover = model.hover
    let frame = model.viewport
    let y = (hover?.rect.y ?? 0) - frame.y
    let x = (hover?.rect.x ?? 0) - frame.x
    // Both captions stay mounted. A hover changes only their position and paint.
    ZStack(alignment: .topLeading) {
      ForEach(FeedLink.allCases, id: \.self) { link in
        Text(link.title)
          .font(ReferenceFonts.shared.font(12))
          .padding(8)
          .frame(maxWidth: 250)
          .background(theme.palette.surfaceElevated)
          .border(theme.palette.border, width: 1)
          .cornerRadius(8)
          .offset(x: max(0, min(x, frame.width - 250)), y: y < 60 ? y + 34 : y - 60)
          .opacity(hover?.link == link ? 1 : 0)
          .accessibilityHidden(true)
      }
    }
    .allowsHitTesting(false)
  }
}

struct FeedLinks: View {
  let model: ReferenceFeed
  let color: Color
  @Environment(\.theme) private var theme
  @Environment(\.reducedMotion) private var reducedMotion
  @State private var open: FeedLink?

  var body: some View {
    let font = ReferenceFonts.shared.font(Float(model.zoom))
    let code = StyledTextRun(
      "label(_:)", fontFamily: ReferenceFonts.shared.mono,
      fontFeatures: ["liga": 0, "calt": 0, "tnum": 1],
      layoutInsets: .init(leading: 4, trailing: 4), keepTogether: true,
      background: .init(fill: theme.palette.foreground.opacity(0.08), cornerRadius: 4))
    VStack(alignment: .leading, spacing: 4) {
      GlueStack(color: color) {
        Text(styledRuns: [chip(.ada), StyledTextRun(" reviewed "), code], allowedSchemes: ["hub"])
          .font(font).id("feed.mention").bubble()
        Text(styledRuns: [chip(.report)], allowedSchemes: ["hub"])
          .font(font).id("feed.report").bubble()
      }
      if let open {
        Text(open.detail)
          .font(font)
          .padding(10)
          .background(theme.palette.accentSubtle)
          .cornerRadius(10)
          .id("feed.destination")
          .transition(reducedMotion ? AnyTransition.identity : FeedMotion.paneGrow)
      }
    }
  }

  private static let favicon = Image(
    svg: """
      <rect width="24" height="24" rx="6" fill="#008178" stroke="none"/>
      <path d="M6 17V12 M12 17V6 M18 17V9" stroke="white" stroke-width="3"/>
      """, name: "Activity", size: 14)

  @AppActor private func chip(_ link: FeedLink) -> StyledTextRun {
    let hasIcon = link == .report
    let label = hasIcon ? "\u{FFFC} " + link.title : "@Ada"
    return StyledTextRun(
      label, color: theme.palette.accent, weight: .medium, link: link.rawValue,
      layoutInsets: .init(leading: 4, trailing: 4), keepTogether: true, maxInlineWidth: 260,
      truncationMode: .tail,
      attachment: hasIcon ? .init(id: 1, width: 14, ascent: 12, descent: 2) : nil,
      background: .init(
        fill: theme.palette.accent.opacity(0.08), hoverFill: theme.palette.accent.opacity(0.2),
        cornerRadius: 5, verticalPadding: 2),
      selectionGranularity: .atomic, copyReplacement: hasIcon ? link.rawValue : label,
      attachmentImage: hasIcon ? Self.favicon : nil,
      linkID: link.rawValue,
      onOpen: { url in
        guard let destination = FeedLink(rawValue: url) else { return }
        open = open == destination ? nil : destination
        model.hover = nil
      },
      onHover: { entered, rect, truncated in
        if entered {
          model.inlineHit = HoverTip(link: link, rect: rect, truncated: truncated)
        } else if model.inlineHit?.link == link {
          model.inlineHit = nil
          if model.hover != nil { model.hover = nil }
        }
      })
  }
}

private enum BubbleSizes: PreferenceKey {
  static let defaultValue: [SIMD2<Float>] = []
  static func reduce(value: inout [SIMD2<Float>], nextValue: () -> [SIMD2<Float>]) {
    value.append(contentsOf: nextValue())
  }
}

extension View {
  fileprivate func bubble() -> some View {
    padding(horizontal: 8, vertical: 10).background {
      GeometryReader { proxy in
        Box().preference(key: BubbleSizes.self, value: [proxy.size])
      }
    }
  }
}

private struct GlueStack<Content: View>: View {
  let color: Color
  @ViewBuilder let content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: 2, content: content)
      .backgroundPreferenceValue(BubbleSizes.self) { sizes in
        MetaballBackdrop(bubbles: bubbles(sizes), color: color, smoothing: 14)
          .frame(width: .percent(1), height: .percent(1))
          .allowsHitTesting(false)
      }
  }

  private func bubbles(_ sizes: [SIMD2<Float>]) -> [MetaballBackdrop.Bubble] {
    var y: Float = 0
    return sizes.map { size in
      defer { y += size.y + 2 }
      return .init(rect: [0, y, size.x, size.y], radii: .init(repeating: 14))
    }
  }
}
