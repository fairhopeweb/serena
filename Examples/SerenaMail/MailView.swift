import Observation
import Serena

struct MailView: View {
  @Bindable var model: MailModel
  @Environment(\.theme) private var theme
  @Environment(\.viewportSize) private var viewport
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    let compact = viewport.x < 1100
    let hidden =
      model.columnVisibility == .doubleColumn
      || (model.columnVisibility == .automatic && viewport.x < 940)
    let sidebarMax: Float = compact ? 210 : 282
    let reserved = (hidden ? 0 : sidebarMax) + (compact ? 398 : 508)
    let maxThreads = min(max(viewport.x - reserved, 264), 460)
    let visibility = Binding<NavigationSplitViewVisibility>(
      get: { hidden ? .doubleColumn : .all }, set: { model.columnVisibility = $0 })
    let attempt = model.composer.state
    let presented = Binding<Bool>(
      get: { model.composer.state != nil },
      set: { if !$0, let attempt { model.composer.send(.dismiss(attempt)) } })
    VStack(spacing: 0) {
      NavigationSplitView(columnVisibility: visibility, showsHeaderBar: false) {
        MailSidebar(model: model)
          .navigationSplitViewColumnWidth(min: 180, ideal: compact ? 186 : 214, max: sidebarMax)
      } content: {
        MailThreads(model: model, sidebarHidden: hidden, compose: { compose() })
          .navigationSplitViewColumnWidth(min: 264, ideal: compact ? 292 : 352, max: maxThreads)
      } detail: {
        MailDetailPane(model: model) { compose(replyingTo: $0) }
      }
      .navigationSplitViewStyle(.balanced)
      .id("mail-split-view")
      .accessibilityLabel("Mailboxes, threads and message")
    }
    .frame(width: .percent(1), height: .percent(1))
    .sheet(isPresented: presented) {
      if let attempt {
        MailComposerSheetView(model: model, attempt: attempt)
      }
    }
    .environment(\.theme, theme.mailTheme)
    .id("serena-mail-root")
    .accessibilityLabel("Serena Mail")
  }

  @AppActor
  private func compose(replyingTo message: MailMessage? = nil) {
    if openWindow != .default {
      openWindow(id: "composer", value: model.makeComposeDraft(replyingTo: message))
    } else {
      model.openComposerSheet(replyingTo: message)
    }
  }
}

struct MailSidebar: View {
  @Bindable var model: MailModel
  @Environment(\.theme) private var theme
  @Environment(\.safeAreaInsets) private var safeArea

  var body: some View {
    let selection = Binding<MailboxKind?>(
      get: { model.activeLabelFilter == nil ? model.activeMailbox : nil },
      set: { if let box = $0 { model.selectMailbox(box) } })
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 10) {
        studioMark
        Text("Fieldwork")
          .font(.system(size: 18, weight: .bold))
          .foregroundStyle(theme.palette.foreground)
        Spacer()
      }
      .padding(horizontal: 20, vertical: 0)
      .frame(height: 66)
      .fillCrossAxis()
      .windowDragRegion()
      .padding(top: safeArea.leading > 0 ? 28 : 0, leading: 0, bottom: 0, trailing: 0)
      List(selection: selection) {
        Text("Mailboxes")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(theme.palette.foregroundSubtle)
          .padding(horizontal: 12, vertical: 8)
          .accessibilityRole(.heading)
        ForEach(MailboxKind.allCases) { box in
          mailboxRow(box)
            .tag(box)
            .id("mail-sidebar-\(box.rawValue)")
            .accessibilityLabel(box.title)
        }
      }
      .listStyle(.sidebar)
      .frame(height: 274)
      .fillCrossAxis()
      .id("mail-sidebar-list")
      .accessibilityLabel("Mailboxes")
      labels
      Spacer()
      account
    }
    .frame(height: .percent(1), minHeight: .points(0))
    .fillCrossAxis()
    .id("mail-sidebar-pane")
    .accessibilityLabel("Fieldwork account")
  }

  @AppActor
  private var studioMark: some View {
    let ink = theme.palette.accent
    return Canvas { ctx, _ in
      for offset in [Float(0), 8, 16] {
        ctx.fillTriangle([offset, 23], [offset + 7, 2], [offset + 7, 23], color: ink)
      }
    }
    .frame(width: 24, height: 25)
  }

  @AppActor
  private func mailboxRow(_ box: MailboxKind) -> some View {
    let active = model.activeLabelFilter == nil && model.activeMailbox == box
    let count = box == .inbox ? model.unreadInboxCount : (box == .drafts ? model.draftsCount : 0)
    return HStack(alignment: .center, spacing: 11) {
      Image(systemName: box.symbolName, size: 16)
        .foregroundStyle(active ? theme.palette.accent : theme.palette.foregroundMuted)
      Text(box.title)
        .font(.system(size: 14, weight: active ? .semiBold : .regular))
        .foregroundStyle(active ? theme.palette.accent : theme.palette.foreground)
      Spacer()
      if count > 0 {
        Text("\(count)")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(active ? theme.palette.accent : theme.palette.foregroundSubtle)
      }
    }
    .frame(height: 35)
    .padding(horizontal: 12, vertical: 0)
    .fillCrossAxis()
  }

  @AppActor
  private var labels: some View {
    VStack(alignment: .leading, spacing: 1) {
      Button {
        model.labelsExpanded.toggle()
      } label: {
        HStack(alignment: .center, spacing: 6) {
          Text("Labels").font(.system(size: 12, weight: .medium))
          Spacer()
          Image(systemName: model.labelsExpanded ? "chevron-down" : "chevron-right", size: 13)
        }
        .foregroundStyle(theme.palette.foregroundSubtle)
        .padding(horizontal: 12, vertical: 0)
        .frame(width: .percent(1), height: .points(34))
      }
      .buttonStyle(.plain)
      .fillCrossAxis()
      .id("mail-labels-disclosure")
      .accessibilityLabel(model.labelsExpanded ? "Hide labels" : "Show labels")
      if model.labelsExpanded {
        ForEach(MailLabelKind.allCases) { label in
          let active = model.activeLabelFilter == label
          Button {
            model.toggleLabelFilter(label)
          } label: {
            HStack(alignment: .center, spacing: 11) {
              Circle().fill(label.dotColor).frame(width: 9, height: 9)
              Text(label.title)
                .font(.system(size: 13.5, weight: active ? .semiBold : .regular))
                .foregroundStyle(theme.palette.foregroundMuted)
              Spacer()
            }
            .padding(horizontal: 15, vertical: 0)
            .frame(width: .percent(1), height: .points(33))
            .background(active ? theme.palette.selection : Color.clear)
            .cornerRadius(8)
          }
          .buttonStyle(.plain)
          .fillCrossAxis()
          .id("mail-label-\(label.rawValue)")
          .accessibilityLabel(label.title)
        }
      }
    }
    .padding(horizontal: 8, vertical: 4)
    .fillCrossAxis()
  }

  @AppActor
  private var account: some View {
    HStack(alignment: .center, spacing: 10) {
      MailAvatar(initials: "ER", color: mailColor(0x316760))
      VStack(alignment: .leading, spacing: 1) {
        Text("Ellis Reed").font(.system(size: 13, weight: .semiBold))
          .foregroundStyle(theme.palette.foreground)
        Text("ellis@example.com").font(.system(size: 11)).lineLimit(1)
          .foregroundStyle(theme.palette.foregroundSubtle)
      }
      .flexShrink(1)
      Spacer()
    }
    .padding(horizontal: 12, vertical: 16)
    .fillCrossAxis()
    .id("mail-account-header")
    .accessibilityLabel("Ellis Reed, ellis@example.com. Synced, 2.4 GB of 50 GB used.")
    .help("Synced · 2.4 GB of 50 GB used")
  }
}
