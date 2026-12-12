import Logging
import Serena

@AppActor
struct StudioReviewView: View {
  @Bindable var review: StudioReview
  let supportsInspector: Bool
  @Environment(\.theme) private var theme
  @Environment(\.openWindow) private var openWindow
  @Environment(\.viewportSize) private var viewport
  @AppStorage("studio.review.numbers") private var showNumbers = true

  var body: some View {
    let token = review.attempt
    VStack(alignment: .leading, spacing: 0) {
      repositoryBar
      Divider()
      switch review.load {
      case .ready(let patch) where !patch.rows.isEmpty:
        searchBar
        Divider()
        diff(patch, numbers: showNumbers)
        Divider()
      default:
        Spacer()
      }
      HStack(alignment: .center, spacing: 16) {
        Text(review.summary)
          .font(theme.typography.callout)
          .foregroundStyle(theme.palette.foregroundMuted)
          .id("review-status")
        Spacer()
        if let result = review.searchResult {
          Text(result).font(theme.typography.callout).id("review-search-result")
        }
      }
      .padding(horizontal: 16)
      .frame(height: 40)
      .fillCrossAxis()
      .background(theme.palette.surfaceSubtle)
    }
    .frame(width: .percent(1), height: .percent(1))
    .background(theme.palette.canvas)
    .id("review-root")
    .accessibilityLabel("Unstaged Git review")
    .task(id: token) { await review.loadIfNeeded(for: token) }
  }

  private var repositoryBar: some View {
    HStack(alignment: .center, spacing: 12) {
      Text("Unstaged changes")
        .font(theme.typography.callout)
        .fontWeight(.bold)
        .accessibilityAddTraits(.isHeader)
      TextField("Repository path", text: $review.draft)
        .frame(minWidth: 80, minHeight: 32)
        .flexGrow(1).flexShrink(1)
        .id("review-path").accessibilityLabel("Repository path")
        .onSubmit { review.open() }
      Button("Open") { review.open() }
        .buttonStyle(.borderedProminent)
        .id("review-open").accessibilityLabel("Open or reload repository")
      if supportsInspector {
        Button("Inspector") { openWindow(id: "review-inspector") }
          .buttonStyle(.bordered)
          .id("review-window").accessibilityLabel("Open review inspector window")
      }
    }
    .padding(horizontal: 16)
    .frame(height: 56)
    .fillCrossAxis()
    .background(theme.palette.surface)
  }

  private var searchBar: some View {
    HStack(alignment: .center, spacing: 12) {
      TextField("Find in patch", text: $review.search)
        .submitLabel(.search)
        .accessibilityAddTraits(.isSearchField)
        .frame(minWidth: 80, minHeight: 32)
        .flexGrow(1).flexShrink(1)
        .id("review-query").accessibilityLabel("Find in patch")
        .onSubmit { review.findNext() }
      Button("Find next") { review.findNext() }
        .buttonStyle(.bordered)
        .id("review-find").accessibilityLabel("Find next match")
      Button("Next hunk") { review.nextHunk() }
        .buttonStyle(.bordered)
        .id("review-hunk").accessibilityLabel("Jump to next hunk")
      Toggle("Patch numbers", isOn: $showNumbers)
        .toggleStyle(.checkbox)
        .frame(minHeight: 32)
        .id("review-numbers").accessibilityLabel("Show patch line numbers")
    }
    .padding(horizontal: 16)
    .frame(height: 52)
    .fillCrossAxis()
    .background(theme.palette.surfaceSubtle)
  }

  private func diff(_ patch: StudioPatch, numbers: Bool) -> some View {
    let height = StudioReview.rowHeight
    return List(
      count: patch.rows.count, controller: review.list, estimatedRowHeight: Double(height),
      selection: review.selection
    ) { index in
      let text = patch.rows[index]
      HStack(alignment: .center, spacing: 12) {
        if numbers {
          Text("\(index + 1)")
            .font(theme.typography.mono)
            .foregroundStyle(theme.palette.foregroundSubtle)
            .frame(width: 64, alignment: .trailing)
            .id("review-number-\(index)")
        }
        Text(text)
          .font(theme.typography.mono)
          .lineLimit(1)
          .foregroundStyle(theme.palette.foreground)
          .id("review-line-\(index)")
          .textSelection(.enabled)
      }
      .padding(horizontal: 12)
      .frame(width: .percent(1), height: .points(height))
      .background(background(text, current: review.cursor == index))
    }
    .frame(width: .percent(1), height: .points(max(26, viewport.y - 151)))
    .id("review-diff")
    .accessibilityLabel("Unstaged patch for \(review.path)")
  }

  private func background(_ line: String, current: Bool) -> Color {
    let palette = theme.palette
    if current { return palette.accentSubtle }
    switch line.first {
    case "+": return palette.success.scaledOpacity(by: 0.12)
    case "-": return palette.danger.scaledOpacity(by: 0.12)
    case "@": return palette.surfaceInteractive
    default: return palette.surface
    }
  }
}

struct StudioReviewInspector: View {
  let review: StudioReview
  @Environment(\.theme) private var theme

  var body: some View {
    let token = review.attempt
    VStack(alignment: .leading, spacing: 12) {
      Text("Review inspector").font(theme.typography.title).accessibilityAddTraits(.isHeader)
      Text(review.path).font(theme.typography.callout).textSelection(.enabled)
      Text(review.summary).foregroundStyle(theme.palette.foregroundMuted)
      Divider()
      switch review.load {
      case .ready(let patch):
        if let cursor = review.cursor {
          Text("Patch line \(cursor + 1)").font(theme.typography.callout)
          Text(patch.rows[cursor]).font(theme.typography.mono)
            .id("review-inspector-text").textSelection(.enabled)
        } else {
          Text("Select a patch line, find a match, or jump to a hunk to inspect it here.")
        }
      case .failed:
        Button("Retry") { review.reload() }
          .buttonStyle(.bordered)
          .id("review-inspector-retry").accessibilityLabel("Retry reading the repository")
      case .loading:
        EmptyView()
      }
      Spacer()
    }
    .padding(20)
    .frame(width: .percent(1), height: .percent(1))
    .background(theme.palette.canvas)
    .id("review-inspector-root")
    .accessibilityLabel("Review inspector")
    .onAppear { Logger.current.info("Studio review inspector mounted") }
    .task(id: token) { await review.loadIfNeeded(for: token) }
  }
}
