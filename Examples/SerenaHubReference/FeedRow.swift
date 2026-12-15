import Serena
import SerenaMarkdown

extension ReferenceFeed {
  static let table = """
    | Runs | Expected label |
    | ---: | :--- |
    | 0 | Show the plural even when no runs have finished |
    | 1 | Use the singular form |
    | 4 | Include all runs in the same hour |
    """

  func plainText(_ key: Int) -> String {
    if let message = message(key) {
      guard !message.attachments.isEmpty else { return message.text }
      var lines = message.text.isEmpty ? [] : [message.text]
      lines += message.attachments.map { "[\($0.title)]" }
      return lines.joined(separator: "\n")
    }
    if key == initialCount - 2 { return "@Ada reviewed label(_:)\n" + FeedLink.report.title }
    if key == initialCount - 3 { return Self.table }
    switch key.magnitude % 5 {
    case 0: return "Can you check the hourly totals?"
    case 1: return "Each column counts the runs that started in that hour, including retries."
    case 2:
      return "What happens if only one run finishes? The summary still says “1 runs”."
    case 3: return "I’ll update the label and add a test for zero, one and several runs."
    default: return "Please show the expected output before merging."
    }
  }
}

struct FeedRow: View {
  let model: ReferenceFeed
  let key: Int
  @State private var expanded = false
  @Environment(\.theme) private var theme
  @Environment(\.reducedMotion) private var reducedMotion

  var body: some View {
    let message = model.message(key)
    let isLink = key == model.initialCount - 2
    let sent = message?.sent ?? (key.isMultiple(of: 2) && key < model.initialCount - 3)
    let author = isLink ? "Review bot" : (sent ? "You" : "Ada")
    let alignment: HorizontalAlignment = sent ? .trailing : .leading
    let color = sent ? theme.palette.accent.opacity(0.14) : theme.palette.surfaceSubtle
    VStack(alignment: alignment, spacing: 4) {
      Button("\(author)   ·   \(key + 1)") { expanded.toggle() }
        .buttonStyle(.plain)
        .font(ReferenceFonts.shared.font(11, weight: 550).monospacedDigit())
        .foregroundStyle(theme.palette.foregroundMuted)
        .frame(minHeight: 24)
        .accessibilityHint("Show message details")
        .id("author.\(key)")
      if isLink {
        FeedLinks(model: model, color: color)
      } else if key == model.initialCount - 3 {
        MarkdownView(ReferenceFeed.table, keyPrefix: "checks")
          .environment(\.textScale, Float(model.zoom) / 14)
          .fillCrossAxis()
      } else if let message, !message.attachments.isEmpty {
        VStack(alignment: alignment, spacing: 6) {
          if !message.text.isEmpty {
            Text(message.text)
              .font(ReferenceFonts.shared.font(Float(model.zoom)))
              .textSelection(.enabled)
          }
          ForEach(message.attachments) { item in
            FeedAttachment(item: item)
          }
        }
        .padding(horizontal: 12, vertical: 8)
        .background(color)
        .cornerRadius(14)
        .id("body.\(key)")
        .transition(reducedMotion ? AnyTransition.identity : message.insertion)
        .onAppear { message.insertion = .identity }
      } else {
        Text(model.plainText(key))
          .font(ReferenceFonts.shared.font(Float(model.zoom)))
          .textSelection(.enabled)
          .padding(horizontal: 12, vertical: 8)
          .background(color)
          .cornerRadius(14)
          .id("body.\(key)")
          .transition(reducedMotion ? AnyTransition.identity : message?.insertion ?? .identity)
          // Returning to a sent message via history should not launch it again.
          .onAppear { message?.insertion = .identity }
      }
      if expanded {
        Text("\(model.thread) · Message \(key + 1)")
          .font(ReferenceFonts.shared.font(12).monospacedDigit())
          .foregroundStyle(theme.palette.foregroundMuted)
          .padding(8)
          .background(theme.palette.surface)
          .cornerRadius(10)
          .id("details.\(key)")
          .transition(reducedMotion ? AnyTransition.identity : FeedMotion.paneGrow)
      }
    }
    .padding(top: 6, leading: 16, bottom: 8, trailing: isLink ? 8 : 16)
    .fillCrossAxis()
    .id("row.\(key)")
  }
}

private struct FeedAttachment: View {
  let item: ComposerAttachment
  @Environment(\.clipboard) private var clipboard
  @Environment(\.theme) private var theme

  var body: some View {
    HStack(spacing: 8) {
      Text(item.title)
        .font(ReferenceFonts.shared.font(12, weight: 550))
        .lineLimit(1)
        .flexShrink(1)
        .osDraggable(item.data)
        .id("attachment.\(item.id)")
      Button("Copy") { clipboard.write(item.data.payload) }
        .buttonStyle(.plain)
        .font(ReferenceFonts.shared.font(12, weight: 580))
        .foregroundStyle(theme.palette.accent)
        .accessibilityLabel("Copy \(item.title)")
        .id("attachment.copy.\(item.id)")
    }
    .padding(horizontal: 10, vertical: 6)
    .background(theme.palette.surface)
    .cornerRadius(8)
  }
}

/// Keep transitions in the row's coordinate space so both endpoints inherit live scrolling.
enum FeedMotion {
  static let sendFlight = AnyTransition.asymmetric(
    insertion: .move(edge: .bottom).combined(with: .opacity).animation(.easeOut(duration: 0.22)),
    removal: .identity)
  static let paneGrow = AnyTransition.asymmetric(
    insertion: .scale(x: 1, y: 0.15, anchor: .top).combined(with: .opacity)
      .animation(.easeOut(duration: 0.18)),
    removal: .identity)
}
