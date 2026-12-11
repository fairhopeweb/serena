import Observation
import Serena

struct MailDetailPane: View {
  @Bindable var model: MailModel
  let reply: @AppActor (MailMessage) -> Void
  @Environment(\.theme) private var theme
  @Environment(\.viewportSize) private var viewport

  @AppActor private var margin: Float { viewport.x < 1100 ? 22 : 42 }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let message = model.activeMessage {
        actions(message).flexShrink(0)
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 26) {
            Text(message.subject)
              .font(.system(size: viewport.x < 1100 ? 26 : 32, weight: .semiBold))
              .foregroundStyle(theme.palette.foreground)
              .fillCrossAxis()
              .id("mail-detail-header")
              .accessibilityRole(.heading)
            sender(message)
            letter(message)
            if message.hasAttachments {
              MailAttachments(attachments: message.attachments)
            }
            quotedMessage(message)
          }
          .padding(horizontal: margin, vertical: 24)
          .frame(maxWidth: 790)
          .fillCrossAxis()
        }
        .frame(minHeight: 0)
        .flexGrow(1)
        .flexShrink(1)
        .fillCrossAxis()
        .id("mail-thread-\(message.id)")
        .accessibilityLabel(message.subject)
      } else {
        ContentUnavailableView("No message selected", systemImage: "envelope.open")
          .flexGrow(1).fillCrossAxis()
      }
      if let banner = model.statusBanner {
        HStack(alignment: .center, spacing: 8) {
          Text(banner).font(.system(size: 13, weight: .medium))
            .foregroundStyle(theme.palette.accent).lineLimit(1).flexShrink(1)
          Spacer()
          MailIconButton(id: "mail-status-dismiss", label: "Dismiss", symbol: "x") {
            model.statusBanner = nil
          }
        }
        .padding(horizontal: margin, vertical: 4)
        .background(theme.palette.selection)
        .fillCrossAxis()
      }
      if let message = model.activeMessage {
        if message.savedDraft != nil {
          Button("Continue writing") { reply(message) }
            .buttonStyle(.borderedProminent)
            .id("mail-edit-draft")
            .accessibilityLabel("Continue writing")
            .padding(horizontal: margin, vertical: 24)
        } else {
          quickReply(message).id("mail-reply-\(message.id)").flexShrink(0)
        }
      }
    }
    .frame(height: .percent(1), minHeight: .points(0))
    .fillCrossAxis()
    .flexGrow(1)
    .flexShrink(1)
    .id("mail-detail-pane")
    .accessibilityLabel("Conversation")
    .onChange(of: model.activeMessage?.id) { _, _ in model.quotedExpanded = false }
  }

  @AppActor
  private func actions(_ message: MailMessage) -> some View {
    HStack(alignment: .center, spacing: 6) {
      Circle().fill(message.label.dotColor).frame(width: 8, height: 8)
      Text(message.label.title).font(.system(size: 13, weight: .medium))
        .foregroundStyle(theme.palette.foregroundMuted)
      Spacer()
      MailIconButton(
        id: "mail-toolbar-star", label: message.isStarred ? "Remove star" : "Star",
        symbol: message.isStarred ? "star.fill" : "star",
        tint: message.isStarred ? theme.palette.warning : nil
      ) {
        model.toggleStar(id: message.id)
      }
      MailIconButton(
        id: "mail-toolbar-read", label: message.isUnread ? "Mark read" : "Mark unread",
        symbol: message.isUnread ? "envelope.open" : "envelope"
      ) {
        model.toggleRead(id: message.id)
      }
      MailIconButton(id: "mail-toolbar-archive", label: "Archive", symbol: "archivebox") {
        model.archiveMessage(id: message.id)
      }
      MailIconButton(id: "mail-toolbar-trash", label: "Delete", symbol: "trash") {
        model.trashMessage(id: message.id)
      }
      Box().frame(width: 1, height: 18).background(theme.palette.border)
      MailIconButton(
        id: "mail-toolbar-reply", label: message.savedDraft == nil ? "Reply" : "Edit draft",
        symbol: message.savedDraft == nil ? "arrow.turn.up.left" : "square.and.pencil"
      ) {
        reply(message)
      }
    }
    .padding(horizontal: margin, vertical: 0)
    .frame(height: 66)
    .fillCrossAxis()
    .windowDragRegion()
  }

  @AppActor
  private func sender(_ message: MailMessage) -> some View {
    HStack(alignment: .center, spacing: 12) {
      MailAvatar(initials: message.senderInitials, color: message.avatarColor, size: 42)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .center, spacing: 8) {
          Text(message.senderName).font(.system(size: 15, weight: .semiBold))
            .foregroundStyle(theme.palette.foreground)
          if viewport.x >= 1150 {
            Text(message.senderEmail).font(.system(size: 12))
              .foregroundStyle(theme.palette.foregroundSubtle)
              .lineLimit(1).flexShrink(1)
          }
        }
        Text("To \(message.recipients)").font(.system(size: 12.5))
          .foregroundStyle(theme.palette.foregroundSubtle).lineLimit(1)
      }
      .flexShrink(1)
      .help(message.senderEmail)
      Spacer()
      Text(message.fullTimestamp).font(.system(size: 12.5))
        .foregroundStyle(theme.palette.foregroundSubtle)
        .fixedSize(horizontal: true, vertical: false)
    }
    .fillCrossAxis()
  }

  @AppActor
  private func letter(_ message: MailMessage) -> some View {
    let style = TextStyle(
      fontFamily: "SerenaSans", fontSize: 15.5, weight: .regular,
      color: theme.palette.foreground, lineHeightMultiple: 1.34)
    let runs = message.paragraph.split(separator: "*", omittingEmptySubsequences: false)
      .enumerated().map { index, part in
        if index.isMultiple(of: 2) { return StyledTextRun(text: String(part)) }
        let slug = part.split(separator: " ").joined(separator: "-")
        return StyledTextRun(
          text: String(part), color: theme.palette.accent, underline: true,
          link: "https://example.com/\(slug)")
      }
    return VStack(alignment: .leading, spacing: 14) {
      Text(message.outgoingTo != nil ? "Hi \(message.replyTo.firstName)," : "Hi Ellis,")
        .font(style)
      Text(message.lead).font(style).fillCrossAxis().id("mail-body-p1")
      Text(styledRuns: runs, style: style, onOpenLink: { model.recordOpenedLink($0) })
        .fillCrossAxis().id("mail-body-links")
        .accessibilityLabel(runs.map(\.text).joined())
      if !message.closing.isEmpty {
        Text(message.closing).font(style).fillCrossAxis().id("mail-body-p3")
      }
      Text(message.firstName).font(style)
    }
    .textSelection(.enabled)
    .fillCrossAxis()
  }

  @AppActor
  private func quotedMessage(_ message: MailMessage) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        model.quotedExpanded.toggle()
      } label: {
        HStack(alignment: .center, spacing: 8) {
          Image(systemName: model.quotedExpanded ? "chevron-down" : "chevron-right", size: 13)
          Text("Earlier message").font(.system(size: 13, weight: .medium))
          Text(message.quotedTimestamp).font(.system(size: 12))
        }
        .foregroundStyle(theme.palette.foregroundSubtle)
        .frame(height: 30)
      }
      .buttonStyle(.plain)
      .id("mail-quoted-disclosure")
      .accessibilityLabel(model.quotedExpanded ? "Hide quoted message" : "Show quoted message")
      if model.quotedExpanded {
        Text(message.quotedBody)
          .font(.system(size: 14)).foregroundStyle(theme.palette.foregroundMuted)
          .textSelection(.enabled).fillCrossAxis().id("mail-quoted-body")
      }
    }
    .fillCrossAxis()
  }

  @AppActor
  private func quickReply(_ message: MailMessage) -> some View {
    let binding = model.replyText(for: message.id)
    return HStack(alignment: .center, spacing: 10) {
      HStack(alignment: .center, spacing: 10) {
        Image(systemName: "arrow.turn.up.left", size: 16)
          .foregroundStyle(theme.palette.foregroundSubtle)
        TextField("Reply to \(message.replyTo.firstName)…", text: binding)
          .textFieldStyle(.plain)
          .frame(minWidth: 72, minHeight: 34)
          .flexGrow(1).flexShrink(1)
          .id("mail-quick-reply-field")
          .accessibilityLabel("Reply to \(message.replyTo.name)")
        MailSendButton(id: "mail-quick-reply-send") { model.sendQuickReply(to: message.id) }
      }
      .padding(top: 10, leading: 16, bottom: 10, trailing: 10)
      .background(theme.palette.surfaceInteractive)
      .cornerRadius(12)
      .flexGrow(1)
      .flexShrink(1)
    }
    .padding(top: 12, leading: margin, bottom: 24, trailing: margin)
    .fillCrossAxis()
  }
}
