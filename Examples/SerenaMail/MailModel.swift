import Observation
import Serena

struct ComposeDraft: Hashable, Sendable, Identifiable {
  let id: String
  var to = ""
  var cc = ""
  var subject = ""
  var body = ""
}

enum Composer: StateMachine {
  enum Event: Sendable {
    case present
    case dismiss(Attempt)
    case send(Attempt, String)
  }

  static func step(
    state: inout Attempt?, sequence: inout AttemptSequence, event: Event
  ) -> Effects<String> {
    switch event {
    case .present:
      state = sequence.next()
    case .dismiss(let attempt) where state == attempt:
      state = nil
    case .send(let attempt, let address) where state == attempt:
      state = nil
      return .one("Message sent to \(address)")
    default: break
    }
    return .none
  }
}

enum MailSearchToken: String, CaseIterable, SearchTokenIdentifiable {
  case fromTeam = "team"
  case hasAttachment = "files"
  case unreadOnly = "unread"

  var id: String { rawValue }

  var label: String {
    switch self {
    case .fromTeam: "Studio"
    case .hasAttachment: "Files"
    case .unreadOnly: "Unread"
    }
  }
}

enum MailboxKind: String, CaseIterable, Sendable, Hashable, Identifiable {
  case inbox, starred, sent, drafts, archive, trash

  var id: String { rawValue }
  var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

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
}

enum MailLabelKind: String, CaseIterable, Sendable, Hashable, Identifiable {
  case projects, materials, studio, events

  var id: String { rawValue }
  var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

  var dotColor: Color {
    switch self {
    case .projects: mailColor(0xD9835B)
    case .materials: mailColor(0x749C81)
    case .studio: mailColor(0x8498C9)
    case .events: mailColor(0xB68DB7)
    }
  }
}

struct MailAttachment: Identifiable, Sendable, Equatable {
  enum Artwork: Sendable { case elevation, garden, document }

  let filename: String
  let sizeLabel: String
  let artwork: Artwork
  var id: String { String(filename.prefix { $0 != "." }).lowercased() }
}

struct MailRecipient: Sendable, Equatable {
  let name: String
  let email: String

  var firstName: String { String(name.prefix { $0 != " " }) }
}

struct MailMessage: Identifiable, Sendable, Equatable {
  let id: String
  let senderName: String
  let avatarColor: Color
  var recipients = "me"
  var outgoingTo: MailRecipient?
  var savedDraft: ComposeDraft?
  let subject: String
  let timestamp: String
  var isUnread = false
  var isStarred = false
  var isTeamMember = false
  var mailbox: MailboxKind = .inbox
  let label: MailLabelKind
  let lead: String
  let paragraph: String
  var closing = ""
  var attachments: [MailAttachment] = []
  let quotedTimestamp: String
  let quotedBody: String

  var replyTo: MailRecipient {
    outgoingTo ?? MailRecipient(name: senderName, email: senderEmail)
  }
  var senderEmail: String {
    if outgoingTo != nil { return "ellis@example.com" }
    return senderName.lowercased().split(separator: " ").joined(separator: ".") + "@example.com"
  }
  var senderInitials: String { String(senderName.split(separator: " ").compactMap(\.first)) }
  var firstName: String { String(senderName.prefix { $0 != " " }) }
  var hasAttachments: Bool { !attachments.isEmpty }
  var fullTimestamp: String { timestamp.contains(":") ? "Today, \(timestamp)" : timestamp }
}

@AppActor
@Observable
final class MailModel {
  var selectedMailbox: MailboxKind? = .inbox
  var activeLabelFilter: MailLabelKind?
  var selectedMessageID: String? = "msg-1"
  var columnVisibility: NavigationSplitViewVisibility = .automatic
  var labelsExpanded = true
  var quotedExpanded = false
  var filtersExpanded = false
  var searchQuery = "" { didSet { syncSelectionToFiltered() } }
  var searchTokens: [MailSearchToken] = [] { didSet { syncSelectionToFiltered() } }
  var messages = MailFixtures.allMessages()
  var composer = StateMachineRunner<Composer>(initialState: nil)
  var draft = ComposeDraft(id: "draft-0")
  var statusBanner: String?
  var openedLinks: [String] = []
  private var replies: [String: String] = [:]
  private var draftCounter = 0

  func replyText(for id: String) -> Binding<String> {
    Binding(get: { self.replies[id] ?? "" }, set: { self.replies[id] = $0 })
  }

  var activeMailbox: MailboxKind { selectedMailbox ?? .inbox }
  var title: String { activeLabelFilter?.title ?? activeMailbox.title }
  var unreadInboxCount: Int { messages.count { $0.mailbox == .inbox && $0.isUnread } }
  var draftsCount: Int { messages.count { $0.mailbox == .drafts } }

  var filteredMessages: [MailMessage] {
    let query = searchQuery.trimmingASCIIWhitespace().lowercased()
    return messages.filter { msg in
      if let label = activeLabelFilter {
        guard msg.label == label && msg.mailbox != .trash else { return false }
      } else if activeMailbox == .starred {
        guard msg.isStarred && msg.mailbox != .trash else { return false }
      } else if msg.mailbox != activeMailbox {
        return false
      }
      for token in searchTokens {
        switch token {
        case .fromTeam where !msg.isTeamMember: return false
        case .hasAttachment where !msg.hasAttachments: return false
        case .unreadOnly where !msg.isUnread: return false
        default: break
        }
      }
      return query.isEmpty
        || [msg.senderName, msg.subject, msg.lead, msg.paragraph, msg.closing]
          .contains { $0.lowercased().contains(query) }
    }
  }

  var activeMessage: MailMessage? {
    filteredMessages.first { $0.id == selectedMessageID }
  }

  func toggleFilter(_ token: MailSearchToken) {
    if let index = searchTokens.firstIndex(of: token) {
      searchTokens.remove(at: index)
    } else {
      searchTokens.append(token)
    }
  }

  func clearSearch() {
    searchQuery = ""
    searchTokens = []
    filtersExpanded = false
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
    syncSelectionToFiltered()
  }

  func toggleRead(id: String) {
    guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
    messages[idx].isUnread.toggle()
    statusBanner = messages[idx].isUnread ? "Marked as unread" : "Marked as read"
    syncSelectionToFiltered()
  }

  func archiveMessage(id: String) {
    guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
    messages[idx].mailbox = .archive
    messages[idx].isUnread = false
    statusBanner = "Moved to Archive"
    syncSelectionToFiltered()
  }

  func trashMessage(id: String) {
    guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
    messages[idx].mailbox = .trash
    messages[idx].isUnread = false
    statusBanner = "Moved to Trash"
    syncSelectionToFiltered()
  }

  func recordOpenedLink(_ url: String) {
    openedLinks.append(url)
    statusBanner = "Opened \(url)"
  }

  func makeComposeDraft(replyingTo message: MailMessage? = nil) -> ComposeDraft {
    draftCounter += 1
    var draft = ComposeDraft(id: "draft-\(draftCounter)")
    if let saved = message?.savedDraft {
      draft.to = saved.to
      draft.cc = saved.cc
      draft.subject = saved.subject
      draft.body = saved.body
    } else if let message {
      draft.to = message.replyTo.email
      draft.subject = "Re: \(message.subject)"
    }
    return draft
  }

  func openComposerSheet(replyingTo message: MailMessage? = nil) {
    draft = makeComposeDraft(replyingTo: message)
    composer.send(.present)
  }

  func sendQuickReply(to id: String) {
    guard let current = activeMessage, current.id == id, current.savedDraft == nil,
      let text = replies[id], !text.trimmingASCIIWhitespace().isEmpty
    else { return }
    replies[id] = nil
    statusBanner = "Reply sent to \(current.replyTo.name)"
  }

  func sendComposerDraft(_ attempt: Attempt) {
    let address = draft.to.trimmingASCIIWhitespace()
    guard !address.isEmpty else { return }
    composer.send(.send(attempt, address)).forEachEffect { statusBanner = $0 }
  }

  private func syncSelectionToFiltered() {
    let list = filteredMessages
    if !list.contains(where: { $0.id == selectedMessageID }) {
      selectedMessageID = list.first?.id
    }
  }

  static func preset(for sceneName: String) -> MailModel {
    let model = MailModel()
    if sceneName == "composer-sheet" {
      model.draft = MailFixtures.draft
      model.composer.send(.present)
    }
    return model
  }
}
