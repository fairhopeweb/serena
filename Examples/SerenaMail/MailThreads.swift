import Observation
import Serena

struct MailThreads: View {
  @Bindable var model: MailModel
  let sidebarHidden: Bool
  let compose: @AppActor () -> Void
  @Environment(\.theme) private var theme
  @Environment(\.safeAreaInsets) private var safeArea

  var body: some View {
    let items = model.filteredMessages
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 8) {
        MailIconButton(id: "mail-toolbar-sidebar", label: "Toggle sidebar", symbol: "panel-left") {
          model.columnVisibility = sidebarHidden ? .all : .doubleColumn
        }
        Text(model.title)
          .font(.system(size: 21, weight: .semiBold))
          .foregroundStyle(theme.palette.foreground)
          .lineLimit(1)
        Text("\(items.count)")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(theme.palette.foregroundSubtle)
        Spacer()
        MailIconButton(
          id: "mail-toolbar-compose", label: "Compose message",
          symbol: "square.and.pencil", tint: theme.palette.accent, action: compose)
      }
      .padding(horizontal: 12, vertical: 0)
      .frame(height: 66)
      .fillCrossAxis()
      .windowDragRegion()
      .id("mail-titlebar-drag")
      .flexShrink(0)
      .padding(
        top: sidebarHidden && safeArea.leading > 0 ? 28 : 0, leading: 0, bottom: 0, trailing: 0)
      search.flexShrink(0)
      if items.isEmpty {
        ContentUnavailableView(
          "No messages", systemImage: "search",
          description: Text("Try another mailbox or search.")
        )
        .flexGrow(1)
        .fillCrossAxis()
      } else {
        threadList(items)
      }
    }
    .frame(height: .percent(1), minHeight: .points(0))
    .fillCrossAxis()
    .id("mail-list-pane")
    .accessibilityLabel("Thread list")
  }

  @AppActor
  private func threadList(_ items: [MailMessage]) -> some View {
    List(selection: $model.selectedMessageID) {
      ForEach(items) { message in
        messageRow(message)
          .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Archive") { model.archiveMessage(id: message.id) }
              .id("mail-swipe-archive-\(message.id)")
              .accessibilityLabel("Archive")
            Button("Trash", role: .destructive) { model.trashMessage(id: message.id) }
              .id("mail-swipe-trash-\(message.id)")
              .accessibilityLabel("Trash")
          }
          .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button(message.isStarred ? "Unstar" : "Star") { model.toggleStar(id: message.id) }
              .id("mail-swipe-star-\(message.id)")
              .accessibilityLabel(message.isStarred ? "Unstar" : "Star")
            Button(message.isUnread ? "Read" : "Unread") { model.toggleRead(id: message.id) }
              .id("mail-swipe-read-\(message.id)")
              .accessibilityLabel(message.isUnread ? "Mark read" : "Mark unread")
          }
          .tag(message.id)
          .listRowSeparatorInsets(leading: 64, trailing: 18)
          .listRowInsets(.init(top: 14, leading: 16, bottom: 14, trailing: 16))
          .id("mail-row-\(message.id)")
          .accessibilityLabel("\(message.senderName), \(message.subject)")
      }
    }
    .listStyle(.plain)
    .swipeActionsContainer()
    .frame(minHeight: 0)
    .flexGrow(1)
    .flexShrink(1)
    .fillCrossAxis()
    .id("mail-message-list")
    .accessibilityLabel("\(model.title), \(items.count) threads")
  }

  @AppActor
  private var search: some View {
    let filtering = !model.searchTokens.isEmpty
    return VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .center, spacing: 7) {
        Image(systemName: "search", size: 15)
          .foregroundStyle(theme.palette.foregroundSubtle)
        TextField("Search mail", text: $model.searchQuery)
          .textFieldStyle(.plain)
          .submitLabel(.search)
          .accessibilityAddTraits(.isSearchField)
          .frame(minWidth: 60, minHeight: 32)
          .flexGrow(1)
          .flexShrink(1)
          .onKeyDown { key in
            guard key.code == .backspace, model.searchQuery.isEmpty, !model.searchTokens.isEmpty
            else { return false }
            model.searchTokens.removeLast()
            return true
          }
          .id("mail-search")
          .accessibilityLabel("Search mail")
        if filtering || !model.searchQuery.isEmpty {
          MailIconButton(id: "mail-search-clear", label: "Clear search", symbol: "x") {
            model.clearSearch()
          }
        }
        MailIconButton(
          id: "mail-search-filter", label: "Filter messages",
          symbol: "slider.horizontal.3", tint: filtering ? theme.palette.accent : nil
        ) {
          model.filtersExpanded.toggle()
        }
      }
      .padding(top: 1, leading: 11, bottom: 1, trailing: 3)
      .background(theme.palette.surfaceInteractive)
      .cornerRadius(9)
      .fillCrossAxis()
      if model.filtersExpanded || filtering {
        HStack(alignment: .center, spacing: 4) {
          ForEach(model.filtersExpanded ? MailSearchToken.allCases : model.searchTokens) { token in
            let selected = model.searchTokens.contains(token)
            Button {
              model.toggleFilter(token)
            } label: {
              HStack(spacing: 4) {
                Text(token.label).font(.system(size: 12, weight: .medium))
                if selected { Image(systemName: "x", size: 11) }
              }
              .foregroundStyle(selected ? theme.palette.accent : theme.palette.foregroundMuted)
              .padding(horizontal: 8, vertical: 5)
              .background(selected ? theme.palette.selection : theme.palette.surfaceInteractive)
              .cornerRadius(7)
            }
            .buttonStyle(.plain)
            .id("mail-filter-\(token.rawValue)")
            .accessibilityLabel(selected ? "Remove \(token.label)" : "Filter by \(token.label)")
          }
        }
      }
    }
    .padding(top: 0, leading: 16, bottom: 14, trailing: 16)
    .fillCrossAxis()
  }

  @AppActor
  private func messageRow(_ message: MailMessage) -> some View {
    HStack(alignment: .top, spacing: 12) {
      MailAvatar(initials: message.senderInitials, color: message.avatarColor, size: 36)
      VStack(alignment: .leading, spacing: 3) {
        HStack(alignment: .center, spacing: 6) {
          Text(message.senderName)
            .font(.system(size: 14, weight: message.isUnread ? .bold : .semiBold))
            .foregroundStyle(theme.palette.foreground)
            .lineLimit(1)
            .flexShrink(1)
          if message.isUnread {
            Circle().fill(theme.palette.accent).frame(width: 6, height: 6)
          }
          Spacer()
          if message.hasAttachments {
            Image(systemName: "paperclip", size: 12)
              .foregroundStyle(theme.palette.foregroundSubtle)
          }
          if message.isStarred {
            Image(systemName: "star.fill", size: 13)
              .foregroundStyle(theme.palette.warning)
          }
          Text(message.timestamp)
            .font(.system(size: 11.5, weight: message.isUnread ? .semiBold : .regular))
            .foregroundStyle(
              message.isUnread ? theme.palette.accent : theme.palette.foregroundSubtle
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .fillCrossAxis()
        Text(message.subject)
          .font(.system(size: 13, weight: message.isUnread ? .semiBold : .medium))
          .foregroundStyle(theme.palette.foreground)
          .lineLimit(1)
          .truncationMode(.tail)
          .fillCrossAxis()
        Text(message.lead)
          .font(.system(size: 12.5))
          .foregroundStyle(theme.palette.foregroundSubtle)
          .lineLimit(2)
          .truncationMode(.tail)
          .fillCrossAxis()
      }
      .flexGrow(1)
      .flexShrink(1)
    }
    .fillCrossAxis()
  }
}
