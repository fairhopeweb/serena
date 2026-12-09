import Observation
import Serena

/// Top-level 3-pane Mimestream-grade macOS Mail client view.
struct MailView: View {
  @Bindable var model: MailModel
  @Environment(\.theme) private var theme
  @Environment(\.safeAreaInsets) private var safeArea
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    NavigationStack {
      NavigationSplitView(
        columnVisibility: $model.columnVisibility,
        showsHeaderBar: false
      ) {
        sidebarPane()
          .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
      } content: {
        messageListPane()
          .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 480)
      } detail: {
        MailDetailPane(model: model)
      }
      .navigationSplitViewStyle(.balanced)
      .frame(height: .auto, minHeight: .points(0))
      .flexGrow(1)
      .flexShrink(1)
      .searchable(
        text: $model.searchQuery,
        tokens: $model.searchTokens,
        prompt: "Search"
      ) { token in
        Text(token.label)
      }
      .toolbar {
        ToolbarItem(id: "mail.nav", placement: .navigation) {
          leadingToolbarGroup()
        }
        ToolbarItem(id: "mail.principal", placement: .principal) {
          principalToolbarGroup()
        }
      }
      .id("mail-split-view")
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.canvas)
    .sheet(isPresented: $model.isComposerSheetOpen) {
      MailComposerSheetView(model: model)
    }
    .id("serena-mail-root")
    .accessibilityLabel("Serena Mail")
  }
}

// MARK: - Unified macOS Titlebar Toolbar

extension MailView {
  @AppActor
  private func leadingToolbarGroup() -> some View {
    HStack(alignment: .center, spacing: 6) {
      if safeArea.leading > 0 {
        Box()
          .frame(width: safeArea.leading, height: 1)
          .flexShrink(0)
      }
      toolbarIconButton(
        symbol: "sidebar.left",
        label: "Toggle Sidebar",
        id: "mail-toolbar-sidebar"
      ) {
        model.toggleSidebar()
      }
      toolbarIconButton(
        symbol: "square.and.pencil",
        label: "Compose Message",
        id: "mail-toolbar-compose",
        tint: theme.palette.accent
      ) {
        triggerCompose()
      }
    }
    .flexShrink(0)
  }

  @AppActor
  private func principalToolbarGroup() -> some View {
    let active = model.activeMessage
    let title = model.activeLabelFilter?.title ?? model.activeMailbox.title
    let countLabel = "\(model.filteredMessages.count) threads"
    return HStack(alignment: .center, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(title)
          .font(.system(size: 14, weight: .semiBold))
          .foregroundStyle(theme.palette.foreground)
          .fixedSize(horizontal: true, vertical: false)
        Text(countLabel)
          .font(.system(size: 11.5, weight: .regular))
          .foregroundStyle(theme.palette.foregroundSubtle)
          .fixedSize(horizontal: true, vertical: false)
      }
      .padding(horizontal: 8, vertical: 4)
      .windowDragRegion()
      .id("mail-titlebar-drag")

      Box()
        .frame(width: 1, height: 18)
        .background(theme.palette.border)
        .flexShrink(0)

      HStack(alignment: .center, spacing: 4) {
        toolbarIconButton(
          symbol: "arrow.turn.up.left",
          label: "Reply",
          id: "mail-toolbar-reply"
        ) {
          if let active { triggerCompose(replyingTo: active) }
        }
        toolbarIconButton(
          symbol: "archivebox",
          label: "Archive",
          id: "mail-toolbar-archive"
        ) {
          if let active { model.archiveMessage(id: active.id) }
        }
        toolbarIconButton(
          symbol: active?.isStarred == true ? "star.fill" : "star",
          label: "Star",
          id: "mail-toolbar-star",
          tint: active?.isStarred == true
            ? Color.srgb(red: 0.96, green: 0.72, blue: 0.16)
            : theme.palette.foregroundMuted
        ) {
          if let active { model.toggleStar(id: active.id) }
        }
        toolbarIconButton(
          symbol: "trash",
          label: "Delete",
          id: "mail-toolbar-trash",
          tint: theme.palette.danger
        ) {
          if let active { model.trashMessage(id: active.id) }
        }
      }
      .flexShrink(0)
    }
  }

  @AppActor
  private func toolbarIconButton(
    symbol: String,
    label: String,
    id: String,
    tint: Color? = nil,
    action: @escaping @AppActor () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol, size: 14)
        .foregroundStyle(tint ?? theme.palette.foregroundMuted)
        .frame(width: 16, height: 16)
    }
    .buttonStyle(.plain)
    .padding(horizontal: 7, vertical: 5)
    .background(theme.palette.surfaceSubtle)
    .border(theme.palette.border.scaledOpacity(by: 0.7), width: 1)
    .cornerRadius(theme.radii.sm)
    .accessibilityLabel(label)
    .cursor(.pointer)
    .id(id)
  }

  @AppActor
  private func triggerCompose(replyingTo message: MailMessage? = nil) {
    if openWindow != .default {
      openWindow(id: "composer", value: model.makeComposeDraft(replyingTo: message))
    } else {
      model.openComposerSheet(replyingTo: message)
    }
  }
}

// MARK: - Sidebar Pane

extension MailView {
  @AppActor
  private func sidebarPane() -> some View {
    let mailboxSelection = Binding<MailboxKind?>(
      get: { model.selectedMailbox },
      set: { next in
        if let next {
          model.selectMailbox(next)
        } else {
          model.selectedMailbox = nil
        }
      }
    )
    return VStack(alignment: .leading, spacing: 0) {
      accountHeader()
      Divider()

      List(selection: mailboxSelection) {
        Text("FAVORITES")
          .font(.system(size: 10.5, weight: .semiBold))
          .foregroundStyle(theme.palette.foregroundSubtle)
          .padding(top: 6, leading: 10, bottom: 2, trailing: 10)
          .role(.heading)

        ForEach(MailboxKind.allCases) { mailbox in
          mailboxRow(mailbox)
            .tag(mailbox)
            .id("mail-sidebar-\(mailbox.rawValue)")
        }
      }
      .listStyle(.sidebar)
      .frame(maxHeight: 244)
      .alignSelf(.stretch)
      .onChange(of: model.activeMailbox) { _, _ in
        if model.activeLabelFilter != nil {
          model.activeLabelFilter = nil
        }
      }
      .id("mail-sidebar-list")

      VStack(alignment: .leading, spacing: 4) {
        DisclosureGroup("Labels", isExpanded: $model.labelsExpanded) {
          VStack(alignment: .leading, spacing: 2) {
            ForEach(MailLabelKind.allCases) { label in
              labelRow(label)
            }
          }
        }
        .id("mail-labels-disclosure")
      }
      .padding(horizontal: 10, vertical: 6)
      .alignSelf(.stretch)

      Spacer()
      Divider()
      sidebarFooter()
    }
    .frame(minHeight: 0)
    .alignSelf(.stretch)
    .flexGrow(1)
    .flexShrink(1)
    .id("mail-sidebar-pane")
  }

  @AppActor
  private func accountHeader() -> some View {
    HStack(alignment: .center, spacing: 9) {
      ZStack(alignment: .center) {
        Circle()
          .fill(Color.srgb(red: 0.24, green: 0.54, blue: 0.98))
          .frame(width: 28, height: 28)
        Text("AB")
          .font(.system(size: 11, weight: .bold))
          .foregroundStyle(Color.white)
      }
      .frame(width: 28, height: 28)
      .flexShrink(0)

      VStack(alignment: .leading, spacing: 1) {
        Text("Avery Park")
          .font(.system(size: 12.5, weight: .semiBold))
          .foregroundStyle(theme.palette.foreground)
          .lineLimit(1)
        Text("avery@example.com")
          .font(.system(size: 11, weight: .regular))
          .foregroundStyle(theme.palette.foregroundMuted)
          .lineLimit(1)
      }
      .flexShrink(1)
      Spacer()
      Circle()
        .fill(theme.palette.success)
        .frame(width: 7, height: 7)
        .flexShrink(0)
    }
    .padding(horizontal: 12, vertical: 10)
    .alignSelf(.stretch)
    .id("mail-account-header")
  }

  @AppActor
  private func mailboxRow(_ mailbox: MailboxKind) -> some View {
    let isActive = model.activeLabelFilter == nil && model.activeMailbox == mailbox
    let badgeCount: Int =
      switch mailbox {
      case .inbox: model.unreadInboxCount
      case .drafts: model.draftsCount
      default: 0
      }
    return HStack(alignment: .center, spacing: 8) {
      Image(systemName: mailbox.symbolName, size: 14)
        .foregroundStyle(mailbox.tintColor)
        .frame(width: 16, height: 16)
        .flexShrink(0)
      Text(mailbox.title)
        .font(.system(size: 13, weight: isActive ? .semiBold : .medium))
        .foregroundStyle(theme.palette.foreground)
        .lineLimit(1)
      Spacer()
      if badgeCount > 0 {
        Text("\(badgeCount)")
          .font(.system(size: 11, weight: .semiBold))
          .foregroundStyle(mailbox == .inbox ? Color.white : theme.palette.foregroundMuted)
          .padding(horizontal: 6, vertical: 1.5)
          .background(
            mailbox == .inbox ? theme.palette.accent : theme.palette.surfaceInteractive
          )
          .cornerRadius(theme.radii.pill)
          .flexShrink(0)
      }
    }
    .alignSelf(.stretch)
  }

  @AppActor
  private func labelRow(_ label: MailLabelKind) -> some View {
    let selected = model.activeLabelFilter == label
    return Button {
      model.toggleLabelFilter(label)
    } label: {
      HStack(alignment: .center, spacing: 8) {
        Circle()
          .fill(label.dotColor)
          .frame(width: 8, height: 8)
          .flexShrink(0)
        Text(label.title)
          .font(.system(size: 12.5, weight: selected ? .semiBold : .regular))
          .foregroundStyle(selected ? theme.palette.foreground : theme.palette.foregroundMuted)
          .lineLimit(1)
        Spacer()
      }
      .padding(horizontal: 8, vertical: 4)
      .background(selected ? theme.palette.selection : Color.clear)
      .cornerRadius(theme.radii.sm)
      .alignSelf(.stretch)
    }
    .buttonStyle(.plain)
    .id("mail-label-\(label.rawValue)")
  }

  @AppActor
  private func sidebarFooter() -> some View {
    HStack(alignment: .center, spacing: 6) {
      Image(systemName: "icloud.fill", size: 12)
        .foregroundStyle(theme.palette.foregroundSubtle)
      Text("Synced · 2.4 GB of 50 GB")
        .font(.system(size: 11, weight: .regular))
        .foregroundStyle(theme.palette.foregroundSubtle)
        .lineLimit(1)
      Spacer()
    }
    .padding(horizontal: 12, vertical: 8)
    .alignSelf(.stretch)
  }
}

// MARK: - Middle Message List Pane

extension MailView {
  @AppActor
  private func messageListPane() -> some View {
    let items = model.filteredMessages
    return VStack(alignment: .leading, spacing: 0) {
      messageListHeader(count: items.count)
      Divider()
      if items.isEmpty {
        ContentUnavailableView(
          "No Matching Threads",
          systemImage: "magnifyingglass",
          description: Text("Remove a search token or clear your query to view all mail.")
        )
        .flexGrow(1)
        .alignSelf(.stretch)
      } else {
        List(selection: $model.selectedMessageIDs) {
          ForEach(items) { message in
            messageRow(message)
              .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button("Archive") { model.archiveMessage(id: message.id) }
                  .id("mail-swipe-archive-\(message.id)")
                Button("Trash", role: .destructive) { model.trashMessage(id: message.id) }
                  .id("mail-swipe-trash-\(message.id)")
              }
              .swipeActions(edge: .leading, allowsFullSwipe: false) {
                Button(message.isStarred ? "Unstar" : "Star") {
                  model.toggleStar(id: message.id)
                }
                .id("mail-swipe-star-\(message.id)")
                Button(message.isUnread ? "Read" : "Unread") {
                  model.toggleRead(id: message.id)
                }
                .id("mail-swipe-read-\(message.id)")
              }
              .tag(message.id)
              .listRowSeparatorInsets(leading: 24, trailing: 0)
              .listRowInsets(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 12))
              .id("mail-row-\(message.id)")
          }
        }
        .listStyle(.plain)
        .swipeActionsContainer()
        .frame(minHeight: 0)
        .flexGrow(1)
        .flexShrink(1)
        .alignSelf(.stretch)
        .id("mail-message-list")
      }
    }
    .frame(minHeight: 0)
    .alignSelf(.stretch)
    .flexGrow(1)
    .flexShrink(1)
    .id("mail-list-pane")
  }

  @AppActor
  private func messageListHeader(count: Int) -> some View {
    HStack(alignment: .center, spacing: 6) {
      Text(model.activeLabelFilter?.title ?? model.activeMailbox.title)
        .font(.system(size: 12, weight: .semiBold))
        .foregroundStyle(theme.palette.foreground)
      Spacer()
      Text("\(count) of \(model.messages.count)")
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(theme.palette.foregroundSubtle)
    }
    .padding(horizontal: 12, vertical: 7)
    .background(theme.palette.surfaceSubtle.scaledOpacity(by: 0.6))
    .alignSelf(.stretch)
  }

  @AppActor
  private func messageRow(_ message: MailMessage) -> some View {
    HStack(alignment: .top, spacing: 8) {
      VStack(alignment: .center, spacing: 0) {
        if message.isUnread {
          Circle().fill(theme.palette.accent).frame(width: 7, height: 7)
        } else {
          Box().frame(width: 7, height: 7)
        }
      }
      .padding(top: 5)
      .flexShrink(0)

      VStack(alignment: .leading, spacing: 3) {
        messageRowHeader(message)

        Text(message.subject)
          .font(.system(size: 12.5, weight: message.isUnread ? .semiBold : .regular))
          .foregroundStyle(theme.palette.foreground)
          .lineLimit(1)
          .truncationMode(.tail)
          .alignSelf(.stretch)

        Text(message.preview)
          .font(.system(size: 11.5, weight: .regular))
          .foregroundStyle(theme.palette.foregroundMuted)
          .lineLimit(2)
          .truncationMode(.tail)
          .alignSelf(.stretch)

        if !message.labels.isEmpty {
          messageRowLabels(message.labels)
        }
      }
      .flexGrow(1)
      .flexShrink(1)
    }
    .alignSelf(.stretch)
  }

  @AppActor
  private func messageRowHeader(_ message: MailMessage) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 5) {
      Text(message.senderName)
        .font(.system(size: 13, weight: message.isUnread ? .bold : .medium))
        .foregroundStyle(theme.palette.foreground)
        .lineLimit(1)
        .truncationMode(.tail)
        .flexShrink(1)
      if message.threadCount > 1 {
        Text("\(message.threadCount)")
          .font(.system(size: 10, weight: .semiBold))
          .foregroundStyle(theme.palette.foregroundMuted)
          .padding(horizontal: 5, vertical: 0.5)
          .background(theme.palette.surfaceInteractive)
          .cornerRadius(theme.radii.xs)
          .flexShrink(0)
      }
      Spacer(minLength: 4)
      if message.hasAttachments {
        Image(systemName: "paperclip", size: 11)
          .foregroundStyle(theme.palette.foregroundSubtle)
          .flexShrink(0)
      }
      if message.isStarred {
        Image(systemName: "star.fill", size: 11)
          .foregroundStyle(Color.srgb(red: 0.96, green: 0.72, blue: 0.16))
          .flexShrink(0)
      }
      Text(message.timestamp)
        .font(.system(size: 11, weight: message.isUnread ? .semiBold : .regular))
        .foregroundStyle(
          message.isUnread ? theme.palette.accent : theme.palette.foregroundSubtle
        )
        .layoutPriority(1)
        .fixedSize(horizontal: true, vertical: false)
    }
    .alignSelf(.stretch)
  }

  @AppActor
  private func messageRowLabels(_ labels: [MailLabelKind]) -> some View {
    HStack(alignment: .center, spacing: 4) {
      ForEach(labels) { label in
        HStack(alignment: .center, spacing: 4) {
          Circle().fill(label.dotColor).frame(width: 5, height: 5)
          Text(label.title)
            .font(.system(size: 10, weight: .semiBold))
            .foregroundStyle(theme.palette.foreground)
        }
        .padding(horizontal: 6, vertical: 1.5)
        .background(theme.palette.surface.scaledOpacity(by: 0.78))
        .border(label.dotColor.scaledOpacity(by: 0.45), width: 0.75)
        .cornerRadius(theme.radii.xs)
      }
    }
    .padding(top: 2)
  }
}
