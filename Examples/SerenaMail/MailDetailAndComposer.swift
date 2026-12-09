import Observation
import Serena

/// Right-hand message thread reader pane with baseline-aligned header, selectable body,
/// glyph-accurate inline links, horizontal attachment cards, quoted reply disclosure, and
/// quick-reply bar.
struct MailDetailPane: View {
  @Bindable var model: MailModel
  @Environment(\.theme) private var theme

  var body: some View {
    if let message = model.activeMessage {
      VStack(alignment: .leading, spacing: 0) {
        threadHeader(message)
        Divider()
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 16) {
            senderMetadataCard(message)
            selectableBody(message)
            if !message.attachments.isEmpty {
              attachmentsStrip(message.attachments)
            }
            quotedReplyDisclosure(message)
          }
          .padding(horizontal: 22, vertical: 18)
          .alignSelf(.stretch)
        }
        .frame(minHeight: 0)
        .flexGrow(1)
        .flexShrink(1)
        .alignSelf(.stretch)

        if let banner = model.statusBanner {
          statusStrip(banner)
        }
        Divider()
        quickReplyBar(message)
      }
      .frame(height: .percent(1.0), minHeight: .points(0))
      .alignSelf(.stretch)
      .flexGrow(1)
      .flexShrink(1)
      .background(theme.palette.canvas)
      .id("mail-detail-pane")
    } else {
      ContentUnavailableView(
        "No Message Selected",
        systemImage: "envelope.open",
        description: Text("Choose a thread from the message list to read or reply.")
      )
      .frame(width: .percent(1.0), height: .percent(1.0))
    }
  }

  @AppActor
  private func threadHeader(_ message: MailMessage) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(message.subject)
          .font(.system(size: 18, weight: .bold))
          .foregroundStyle(theme.palette.foreground)
          .lineLimit(2)
          .flexShrink(1)
        ForEach(message.labels) { label in
          HStack(alignment: .center, spacing: 4) {
            Circle().fill(label.dotColor).frame(width: 6, height: 6)
            Text(label.title)
              .font(.system(size: 11, weight: .semiBold))
              .foregroundStyle(theme.palette.foreground)
          }
          .padding(horizontal: 8, vertical: 2.5)
          .background(label.dotColor.scaledOpacity(by: 0.18))
          .border(label.dotColor.scaledOpacity(by: 0.35), width: 1)
          .cornerRadius(theme.radii.pill)
          .fixedSize(horizontal: true, vertical: false)
        }
        Spacer(minLength: 6)
        Text("\(message.threadCount) messages")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(theme.palette.foregroundSubtle)
          .padding(horizontal: 8, vertical: 2.5)
          .background(theme.palette.surfaceSubtle)
          .border(theme.palette.border, width: 1)
          .cornerRadius(theme.radii.pill)
          .layoutPriority(1)
          .fixedSize(horizontal: true, vertical: false)
      }
      .alignSelf(.stretch)
    }
    .padding(horizontal: 22, vertical: 14)
    .background(theme.palette.surface.scaledOpacity(by: 0.7))
    .alignSelf(.stretch)
    .id("mail-detail-header")
  }

  @AppActor
  private func senderMetadataCard(_ message: MailMessage) -> some View {
    HStack(alignment: .center, spacing: 12) {
      ZStack(alignment: .center) {
        Circle()
          .fill(message.avatarColor)
          .frame(width: 36, height: 36)
        Text(message.senderInitials)
          .font(.system(size: 13, weight: .bold))
          .foregroundStyle(Color.white)
      }
      .frame(width: 36, height: 36)
      .flexShrink(0)

      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(message.senderName)
            .font(.system(size: 13.5, weight: .semiBold))
            .foregroundStyle(theme.palette.foreground)
          Text("<\(message.senderEmail)>")
            .font(.system(size: 12, weight: .regular))
            .foregroundStyle(theme.palette.foregroundSubtle)
            .lineLimit(1)
        }
        Text("To: \(message.recipients)")
          .font(.system(size: 11.5, weight: .regular))
          .foregroundStyle(theme.palette.foregroundMuted)
          .lineLimit(1)
      }
      .flexShrink(1)

      Spacer(minLength: 8)

      Text(message.fullTimestamp)
        .font(.system(size: 11.5, weight: .regular))
        .foregroundStyle(theme.palette.foregroundSubtle)
        .layoutPriority(1)
        .fixedSize(horizontal: true, vertical: false)
    }
    .padding(12)
    .background(theme.palette.surface)
    .border(theme.palette.border.scaledOpacity(by: 0.8), width: 1)
    .cornerRadius(theme.radii.md)
    .alignSelf(.stretch)
  }

  @AppActor
  private func selectableBody(_ message: MailMessage) -> some View {
    let bodyStyle = TextStyle(
      fontFamily: "SerenaSans",
      fontSize: 13.5,
      weight: .regular,
      color: theme.palette.foreground,
      lineHeightMultiple: 1.48
    )
    let linkColor = theme.palette.accent
    let runs: [StyledTextRun] = [
      StyledTextRun(text: message.linkedParagraphPrefix),
      StyledTextRun(
        text: message.linkedLabel,
        color: linkColor,
        underline: true,
        link: message.linkedURL
      ),
      StyledTextRun(text: message.linkedParagraphMiddle),
      StyledTextRun(
        text: message.secondLinkLabel,
        color: linkColor,
        underline: true,
        link: message.secondLinkURL
      ),
      StyledTextRun(text: message.linkedParagraphSuffix),
    ]
    return VStack(alignment: .leading, spacing: 12) {
      Text(message.leadParagraph)
        .font(bodyStyle)
        .alignSelf(.stretch)
        .id("mail-body-p1")

      Text(
        styledRuns: runs,
        style: bodyStyle,
        onOpenLink: { url in model.recordOpenedLink(url) }
      )
      .alignSelf(.stretch)
      .id("mail-body-links")

      Text(message.closingParagraph)
        .font(bodyStyle)
        .alignSelf(.stretch)
        .id("mail-body-p3")
    }
    .textSelection(.enabled)
    .alignSelf(.stretch)
  }

  @AppActor
  private func attachmentsStrip(_ attachments: [MailAttachment]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .center, spacing: 6) {
        Image(systemName: "paperclip", size: 12)
          .foregroundStyle(theme.palette.foregroundMuted)
        Text("\(attachments.count) Attachments")
          .font(.system(size: 11.5, weight: .semiBold))
          .foregroundStyle(theme.palette.foregroundMuted)
      }
      HStack(alignment: .center, spacing: 10) {
        ForEach(attachments) { att in
          Button {
            model.statusBanner = "Previewed \(att.filename) (\(att.sizeLabel))"
          } label: {
            HStack(alignment: .center, spacing: 10) {
              ZStack(alignment: .center) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                  .fill(att.accentColor.scaledOpacity(by: 0.16))
                  .frame(width: 34, height: 34)
                Image(systemName: att.symbolName, size: 16)
                  .foregroundStyle(att.accentColor)
              }
              .frame(width: 34, height: 34)
              .flexShrink(0)

              VStack(alignment: .leading, spacing: 2) {
                Text(att.filename)
                  .font(.system(size: 12.5, weight: .semiBold))
                  .foregroundStyle(theme.palette.foreground)
                  .lineLimit(1)
                HStack(alignment: .center, spacing: 6) {
                  Text(att.kindLabel)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(theme.palette.foregroundSubtle)
                  Text(att.sizeLabel)
                    .font(.system(size: 10.5, weight: .semiBold))
                    .foregroundStyle(theme.palette.foregroundMuted)
                    .padding(horizontal: 6, vertical: 1)
                    .background(theme.palette.surfaceSubtle)
                    .cornerRadius(theme.radii.pill)
                }
              }
            }
            .padding(horizontal: 12, vertical: 9)
            .background(theme.palette.surface)
            .border(theme.palette.border, width: 1)
            .cornerRadius(theme.radii.md)
          }
          .buttonStyle(.plain)
          .cursor(.pointer)
          .id("mail-attachment-\(att.id)")
        }
        Spacer()
      }
      .alignSelf(.stretch)
    }
    .alignSelf(.stretch)
  }

  @AppActor
  private func quotedReplyDisclosure(_ message: MailMessage) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      DisclosureGroup("Show quoted message", isExpanded: $model.quotedExpanded) {
        HStack(alignment: .top, spacing: 10) {
          Box()
            .frame(width: 3)
            .background(theme.palette.accent.scaledOpacity(by: 0.6))
            .cornerRadius(2)
            .alignSelf(.stretch)
          VStack(alignment: .leading, spacing: 4) {
            Text("\(message.quotedSender) · \(message.quotedTimestamp)")
              .font(.system(size: 11.5, weight: .semiBold))
              .foregroundStyle(theme.palette.foregroundMuted)
            Text(message.quotedBody)
              .font(.system(size: 12.5, weight: .regular))
              .foregroundStyle(theme.palette.foregroundMuted)
          }
          .flexGrow(1)
        }
        .padding(10)
        .background(theme.palette.surfaceSubtle)
        .cornerRadius(theme.radii.sm)
        .alignSelf(.stretch)
      }
      .id("mail-quoted-disclosure")
    }
    .padding(horizontal: 10, vertical: 6)
    .background(theme.palette.surface.scaledOpacity(by: 0.6))
    .border(theme.palette.border.scaledOpacity(by: 0.7), width: 1)
    .cornerRadius(theme.radii.md)
    .alignSelf(.stretch)
  }

  @AppActor
  private func statusStrip(_ text: String) -> some View {
    HStack(alignment: .center, spacing: 8) {
      Image(systemName: "checkmark.circle.fill", size: 13)
        .foregroundStyle(theme.palette.success)
      Text(text)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(theme.palette.foreground)
      Spacer()
      Button("Dismiss") { model.statusBanner = nil }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(theme.palette.accent)
    }
    .padding(horizontal: 16, vertical: 7)
    .background(theme.palette.accentSubtle)
    .alignSelf(.stretch)
  }

  @AppActor
  private func quickReplyBar(_ message: MailMessage) -> some View {
    HStack(alignment: .center, spacing: 10) {
      TextField("Reply to \(message.senderName)…", text: $model.quickReplyText)
        .frame(minHeight: 34)
        .flexGrow(1)
        .id("mail-quick-reply-field")
      Button {
        model.sendQuickReply()
      } label: {
        HStack(alignment: .center, spacing: 5) {
          Image(systemName: "paperplane", size: 12)
          Text("Send")
        }
      }
      .buttonStyle(.borderedProminent)
      .flexShrink(0)
      .id("mail-quick-reply-send")
    }
    .padding(horizontal: 18, vertical: 12)
    .background(theme.palette.surface)
    .alignSelf(.stretch)
  }
}

// MARK: - Composer Sheet & Secondary Window

/// Modal composer sheet used in single-window and headless runs.
struct MailComposerSheetView: View {
  @Bindable var model: MailModel
  @Environment(\.theme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center, spacing: 8) {
        Text("New Message")
          .font(.system(size: 15, weight: .bold))
          .foregroundStyle(theme.palette.foreground)
        Spacer()
        Button("Cancel") { model.isComposerSheetOpen = false }
          .buttonStyle(.bordered)
          .id("mail-composer-cancel")
        Button("Send") { model.sendComposerDraft() }
          .buttonStyle(.borderedProminent)
          .id("mail-composer-send")
      }
      .alignSelf(.stretch)
      Divider()
      composerFieldRow(label: "To", text: $model.composerTo, id: "mail-composer-to")
      composerFieldRow(label: "Cc", text: $model.composerCc, id: "mail-composer-cc")
      composerFieldRow(label: "Subject", text: $model.composerSubject, id: "mail-composer-subject")
      TextEditor(text: $model.composerBody, placeholder: "Write your message…", minHeight: 160)
        .alignSelf(.stretch)
        .id("mail-composer-body")
    }
    .padding(16)
    .frame(width: 520)
    .id("mail-composer-sheet")
  }

  @AppActor
  private func composerFieldRow(label: String, text: Binding<String>, id: String) -> some View {
    HStack(alignment: .center, spacing: 8) {
      Text(label)
        .font(.system(size: 12, weight: .semiBold))
        .foregroundStyle(theme.palette.foregroundMuted)
        .frame(width: 56, alignment: .trailing)
      TextField(label, text: text)
        .flexGrow(1)
        .id(id)
    }
    .alignSelf(.stretch)
  }
}

/// Parameterized secondary desktop window opened via `@Environment(\.openWindow)(id: "composer")`.
struct MailComposerWindowView: View {
  let draft: ComposeDraft
  @State private var editedDraft: ComposeDraft?
  @State private var sent = false
  @Environment(\.theme) private var theme

  @AppActor
  private var current: ComposeDraft { editedDraft ?? draft }

  @AppActor
  private var toBinding: Binding<String> {
    Binding(
      get: { current.to },
      set: { next in
        var copy = current
        copy.to = next
        editedDraft = copy
      }
    )
  }

  @AppActor
  private var ccBinding: Binding<String> {
    Binding(
      get: { current.cc },
      set: { next in
        var copy = current
        copy.cc = next
        editedDraft = copy
      }
    )
  }

  @AppActor
  private var subjectBinding: Binding<String> {
    Binding(
      get: { current.subject },
      set: { next in
        var copy = current
        copy.subject = next
        editedDraft = copy
      }
    )
  }

  @AppActor
  private var bodyBinding: Binding<String> {
    Binding(
      get: { current.body },
      set: { next in
        var copy = current
        copy.body = next
        editedDraft = copy
      }
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center, spacing: 8) {
        Text(current.subject.isEmpty ? "New Message" : current.subject)
          .font(.system(size: 14, weight: .semiBold))
          .foregroundStyle(theme.palette.foreground)
          .lineLimit(1)
          .windowDragRegion()
        Spacer()
        Button(sent ? "Sent" : "Send") { sent = true }
          .buttonStyle(.borderedProminent)
          .id("mail-window-send")
      }
      .padding(horizontal: 16, vertical: 10)
      .background(theme.palette.surface)
      Divider()
      VStack(alignment: .leading, spacing: 10) {
        TextField("To", text: toBinding).id("mail-window-to")
        TextField("Cc", text: ccBinding).id("mail-window-cc")
        TextField("Subject", text: subjectBinding).id("mail-window-subject")
        TextEditor(text: bodyBinding, placeholder: "Write your message…", minHeight: 220)
          .flexGrow(1)
          .alignSelf(.stretch)
          .id("mail-window-body")
      }
      .padding(16)
      .flexGrow(1)
      .alignSelf(.stretch)
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .background(theme.palette.canvas)
    .id("mail-composer-window")
  }
}
