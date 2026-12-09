import Observation
import Serena

/// Typed payload opened inside the secondary `Compose Message` window group.
struct ComposeDraft: Hashable, Sendable, Identifiable {
  let id: String
  var to: String
  var cc: String
  var subject: String
  var body: String
}

/// Filterable inline search token displayed inside `.searchable(text:tokens:)`.
struct MailSearchToken: SearchTokenIdentifiable, Equatable, Hashable {
  enum Kind: Sendable, Equatable, Hashable {
    case fromTeam
    case hasAttachment
    case unreadOnly
  }

  let id: String
  let label: String
  let kind: Kind
}

/// Primary sidebar mailbox buckets.
enum MailboxKind: String, CaseIterable, Sendable, Hashable, Identifiable {
  case inbox
  case starred
  case sent
  case drafts
  case archive
  case trash

  var id: String { rawValue }

  var title: String {
    switch self {
    case .inbox: "Inbox"
    case .starred: "Starred"
    case .sent: "Sent"
    case .drafts: "Drafts"
    case .archive: "Archive"
    case .trash: "Trash"
    }
  }

  var symbolName: String {
    switch self {
    case .inbox: "tray"
    case .starred: "star"
    case .sent: "paperplane"
    case .drafts: "doc.text"
    case .archive: "archivebox"
    case .trash: "trash"
    }
  }

  var tintColor: Color {
    switch self {
    case .inbox: .srgb(red: 0.24, green: 0.56, blue: 0.99)
    case .starred: .srgb(red: 0.96, green: 0.72, blue: 0.16)
    case .sent: .srgb(red: 0.29, green: 0.71, blue: 0.96)
    case .drafts: .srgb(red: 0.62, green: 0.66, blue: 0.74)
    case .archive: .srgb(red: 0.20, green: 0.75, blue: 0.62)
    case .trash: .srgb(red: 0.94, green: 0.36, blue: 0.34)
    }
  }
}

/// Gmail/Mimestream-style colored label taxonomy.
enum MailLabelKind: String, CaseIterable, Sendable, Hashable, Identifiable {
  case engineering
  case design
  case releases
  case vercel

  var id: String { rawValue }

  var title: String {
    switch self {
    case .engineering: "Engineering"
    case .design: "Design"
    case .releases: "Releases"
    case .vercel: "Vercel"
    }
  }

  var dotColor: Color {
    switch self {
    case .engineering: .srgb(red: 0.26, green: 0.58, blue: 0.99)
    case .design: .srgb(red: 0.72, green: 0.44, blue: 0.98)
    case .releases: .srgb(red: 0.22, green: 0.78, blue: 0.49)
    case .vercel: .srgb(red: 0.96, green: 0.60, blue: 0.20)
    }
  }
}

/// File attachment displayed as a horizontal card in the thread detail pane.
struct MailAttachment: Identifiable, Sendable, Equatable {
  let id: String
  let filename: String
  let sizeLabel: String
  let kindLabel: String
  let symbolName: String
  let accentColor: Color
}

/// Single email thread displayed in the message list and detail pane.
struct MailMessage: Identifiable, Sendable, Equatable {
  let id: String
  let senderName: String
  let senderEmail: String
  let senderInitials: String
  let avatarColor: Color
  let recipients: String
  let subject: String
  let preview: String
  let timestamp: String
  let fullTimestamp: String
  var isUnread: Bool
  var isStarred: Bool
  let isTeamMember: Bool
  var mailbox: MailboxKind
  let labels: [MailLabelKind]
  let threadCount: Int
  let leadParagraph: String
  let linkedParagraphPrefix: String
  let linkedLabel: String
  let linkedURL: String
  let linkedParagraphMiddle: String
  let secondLinkLabel: String
  let secondLinkURL: String
  let linkedParagraphSuffix: String
  let closingParagraph: String
  let attachments: [MailAttachment]
  let quotedSender: String
  let quotedTimestamp: String
  let quotedBody: String

  var hasAttachments: Bool { !attachments.isEmpty }
}

/// Reactive `@Observable` store powering `serena-mail`.
@AppActor
@Observable
final class MailModel {
  var selectedMailbox: MailboxKind? = .inbox
  var activeLabelFilter: MailLabelKind?
  var selectedMessageIDs: Set<String> = ["msg-1"]
  var columnVisibility: NavigationSplitViewVisibility = .all
  var labelsExpanded = true
  var quotedExpanded = false
  var searchQuery = ""
  var searchTokens: [MailSearchToken] = []
  var messages: [MailMessage] = []
  var isComposerSheetOpen = false
  var composerTo = "core-rendering@example.com"
  var composerCc = "design-systems@example.com"
  var composerSubject = "Re: SerenaMetal 120 Hz live resize sign-off"
  var composerBody =
    "Sharing the final frame capture and Metal transaction trace from macOS 27.2."
  var quickReplyText = ""
  var statusBanner: String?
  var openedLinks: [String] = []
  var draftCounter = 1

  var activeMailbox: MailboxKind { selectedMailbox ?? .inbox }

  var unreadInboxCount: Int {
    messages.count { $0.mailbox == .inbox && $0.isUnread }
  }

  var draftsCount: Int {
    messages.count { $0.mailbox == .drafts }
  }

  var filteredMessages: [MailMessage] {
    let query = searchQuery.trimmingASCIIWhitespace().lowercased()
    return messages.filter { msg in
      let matchesBucket: Bool =
        if let label = activeLabelFilter {
          msg.labels.contains(label) && msg.mailbox != .trash
        } else {
          switch activeMailbox {
          case .starred: msg.isStarred && msg.mailbox != .trash
          default: msg.mailbox == activeMailbox
          }
        }
      guard matchesBucket else { return false }
      for token in searchTokens {
        switch token.kind {
        case .fromTeam where !msg.isTeamMember: return false
        case .hasAttachment where !msg.hasAttachments: return false
        case .unreadOnly where !msg.isUnread: return false
        default: break
        }
      }
      if query.isEmpty { return true }
      return msg.senderName.lowercased().contains(query)
        || msg.subject.lowercased().contains(query)
        || msg.preview.lowercased().contains(query)
    }
  }

  var activeMessage: MailMessage? {
    let list = filteredMessages
    if let firstSelected = list.first(where: { selectedMessageIDs.contains($0.id) }) {
      return firstSelected
    }
    return list.first
  }

  func toggleSidebar() {
    columnVisibility = (columnVisibility == .all) ? .doubleColumn : .all
  }

  func selectMailbox(_ box: MailboxKind) {
    activeLabelFilter = nil
    selectedMailbox = box
    syncSelectionToFiltered()
  }

  func toggleLabelFilter(_ label: MailLabelKind) {
    activeLabelFilter = (activeLabelFilter == label) ? nil : label
    syncSelectionToFiltered()
  }

  func toggleStar(id: String) {
    guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
    messages[idx].isStarred.toggle()
    statusBanner = messages[idx].isStarred ? "Starred thread" : "Removed star"
  }

  func toggleRead(id: String) {
    guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
    messages[idx].isUnread.toggle()
    statusBanner = messages[idx].isUnread ? "Marked as unread" : "Marked as read"
  }

  func archiveMessage(id: String) {
    guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
    messages[idx].mailbox = .archive
    messages[idx].isUnread = false
    statusBanner = "Archived \"\(messages[idx].subject)\""
    syncSelectionToFiltered()
  }

  func trashMessage(id: String) {
    guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
    messages[idx].mailbox = .trash
    messages[idx].isUnread = false
    statusBanner = "Moved thread to Trash"
    syncSelectionToFiltered()
  }

  func recordOpenedLink(_ url: String) {
    openedLinks.append(url)
    statusBanner = "Opened \(url)"
  }

  func makeComposeDraft(replyingTo message: MailMessage? = nil) -> ComposeDraft {
    draftCounter += 1
    if let message {
      return ComposeDraft(
        id: "draft-\(draftCounter)",
        to: message.senderEmail,
        cc: "",
        subject: "Re: \(message.subject)",
        body: ""
      )
    }
    return ComposeDraft(
      id: "draft-\(draftCounter)",
      to: composerTo,
      cc: composerCc,
      subject: composerSubject,
      body: composerBody
    )
  }

  func openComposerSheet(replyingTo message: MailMessage? = nil) {
    if let message {
      composerTo = message.senderEmail
      composerCc = ""
      composerSubject = "Re: \(message.subject)"
      composerBody = "Thanks \(message.senderName) — reviewing the trace now."
    }
    isComposerSheetOpen = true
  }

  func sendQuickReply() {
    let trimmed = quickReplyText.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty, let current = activeMessage else { return }
    quickReplyText = ""
    statusBanner = "Reply sent to \(current.senderName)"
  }

  func sendComposerDraft() {
    isComposerSheetOpen = false
    statusBanner = "Sent \"\(composerSubject)\""
  }

  private func syncSelectionToFiltered() {
    let list = filteredMessages
    if list.contains(where: { selectedMessageIDs.contains($0.id) }) { return }
    if let first = list.first {
      selectedMessageIDs = [first.id]
    } else {
      selectedMessageIDs = []
    }
  }

  static func preset(for sceneName: String) -> MailModel {
    let model = MailModel()
    model.messages = MailFixtures.allMessages()
    model.searchTokens = [
      MailSearchToken(id: "from-team", label: "from:team", kind: .fromTeam),
      MailSearchToken(id: "has-attachment", label: "has:attachment", kind: .hasAttachment),
    ]
    model.selectedMessageIDs = ["msg-1"]
    if sceneName == "composer-sheet" {
      model.isComposerSheetOpen = true
    }
    return model
  }
}
