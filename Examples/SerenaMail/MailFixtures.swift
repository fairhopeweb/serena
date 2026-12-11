import Serena

enum MailFixtures {
  static let draft = ComposeDraft(
    id: "draft-orchard",
    to: "mira.bell@example.com",
    cc: "kit.park@example.com",
    subject: "Orchard House walkthrough",
    body: "Hi Mira,\n\nThursday at four works for us. I’ll bring the green tile so we "
      + "can hold it up against the brick in that afternoon light.\n\nSee you there,\nEllis"
  )

  static func allMessages() -> [MailMessage] {
    [orchard, kiln, lunch, library, linen, opening, stairs, proofs, sent, draftMessage, archive]
  }

  private static let orchard = MailMessage(
    id: "msg-1", senderName: "Mira Bell", avatarColor: mailColor(0xA9573D),
    recipients: "me, Kit Park", subject: "Orchard House, west garden", timestamp: "10:42 AM",
    isStarred: true, isTeamMember: true, label: .projects,
    lead: "The pear tree can stay. We moved the garden wall back by two courses of brick, "
      + "just enough to clear the roots and make room for a bench under the branches.",
    paragraph: "I’ve marked the change on the *west elevation* and added a few *site photos* "
      + "from yesterday. The light reaches the kitchen table just after four.",
    closing: "Could you come Thursday? I’d love to see it together before we set the stone.",
    attachments: [
      MailAttachment(filename: "Elevation.pdf", sizeLabel: "2.4 MB", artwork: .elevation),
      MailAttachment(filename: "Garden.jpg", sizeLabel: "1.8 MB", artwork: .garden),
    ],
    quotedTimestamp: "Yesterday, 3:15 PM",
    quotedBody: "How close does the new wall come to the pear tree? It was the first thing "
      + "the family showed us when we visited. I’d hate to lose it."
  )

  private static let kiln = MailMessage(
    id: "msg-2", senderName: "Jonas Lee", avatarColor: mailColor(0x466E86),
    subject: "Glaze tests from the kiln", timestamp: "9:26 AM", isUnread: true,
    label: .materials,
    lead: "The green came out darker than the first batch. In daylight it’s almost olive.",
    paragraph: "I set aside the *speckled tile* and the *satin green* so you can try both on site.",
    closing: "I can drop them off at the studio after lunch.",
    quotedTimestamp: "Tuesday, 11:00 AM", quotedBody: "Could we borrow a pair of fired samples?"
  )

  private static let lunch = MailMessage(
    id: "msg-3", senderName: "Kit Park", avatarColor: mailColor(0x677654),
    recipients: "Studio", subject: "Friday lunch on the roof", timestamp: "8:51 AM",
    isUnread: true, isTeamMember: true, label: .studio,
    lead: "I booked the long table for twelve. If it rains, we’re moving into the model shop.",
    paragraph: "Please check the *lunch list* and add anything I missed to the *market order*.",
    closing: "No need to bring bread. I went a bit overboard at the bakery.",
    quotedTimestamp: "Yesterday, 5:12 PM", quotedBody: "Are we still on for Friday?"
  )

  private static let library = MailMessage(
    id: "msg-4", senderName: "Ada Moss", avatarColor: mailColor(0x826887),
    subject: "A reading room for Eastbank", timestamp: "Yesterday", isStarred: true,
    label: .projects,
    lead:
      "We’re hoping to open the library doors to the river again, starting with the old stacks.",
    paragraph: "Here’s the *library brief* and a link to the *community survey*. Most of the "
      + "children drew window seats.",
    closing: "Would you be interested in a visit next week?",
    attachments: [
      MailAttachment(filename: "Eastbank.pdf", sizeLabel: "880 KB", artwork: .document)
    ],
    quotedTimestamp: "Monday, 4:02 PM", quotedBody: "What plans do you have for the river side?"
  )

  private static let linen = MailMessage(
    id: "msg-5", senderName: "Sol Neves", avatarColor: mailColor(0x91714C),
    subject: "Natural linen, sample lengths", timestamp: "Yesterday", isUnread: true,
    label: .materials,
    lead: "Two metres of each weave are on their way. We tucked a strip of the selvedge in too.",
    paragraph: "The *care notes* and *shrinkage chart* are worth sharing with the upholsterer.",
    quotedTimestamp: "Monday, 3:30 PM", quotedBody: "We’d like enough to hang in a full window."
  )

  private static let opening = MailMessage(
    id: "msg-6", senderName: "Noa Ortiz", avatarColor: mailColor(0x43766F),
    subject: "Opening night at the foundry", timestamp: "Monday", label: .events,
    lead: "The show is up! We left one of the furnaces in the gallery exactly where we found it.",
    paragraph: "The *invitation* has the details. Follow the *footpath* north from the station.",
    closing: "Come early if you can. There’s a tour at six.",
    quotedTimestamp: "Friday, 9:42 AM", quotedBody: "Is the south door open during the show?"
  )

  private static let stairs = MailMessage(
    id: "msg-7", senderName: "Leo Wade", avatarColor: mailColor(0x64728D),
    subject: "Oak stair, handrail detail", timestamp: "Monday", isTeamMember: true,
    label: .projects,
    lead: "I tried the round profile in solid oak. It feels better in the hand than the oval.",
    paragraph: "I put the *section* and *cost sheet* in the project folder.",
    attachments: [MailAttachment(filename: "Oak.pdf", sizeLabel: "1.2 MB", artwork: .document)],
    quotedTimestamp: "Friday, 8:18 AM", quotedBody: "Let’s try both before we order the timber."
  )

  private static let proofs = MailMessage(
    id: "msg-8", senderName: "June May", avatarColor: mailColor(0xA8656B),
    subject: "Proofs for the winter journal", timestamp: "Friday", label: .studio,
    lead: "Have a look at the way the fold cuts across the courtyard on page twelve.",
    paragraph: "You’ll find the *proofs* and *printer’s marks* in the shared folder.",
    quotedTimestamp: "Thursday, 2:04 PM", quotedBody: "Can you try that photo across the spread?"
  )

  private static let sent = MailMessage(
    id: "msg-9", senderName: "Ellis Reed", avatarColor: mailColor(0x316760),
    recipients: "Kit Park",
    outgoingTo: MailRecipient(name: "Kit Park", email: "kit.park@example.com"),
    subject: "Thursday site visit", timestamp: "8:30 AM",
    isTeamMember: true, mailbox: .sent, label: .studio,
    lead: "I’ll meet you by the gate. I’ve got the keys and the long tape.",
    paragraph: "Can you bring a copy of the *plan* and the *survey*?",
    quotedTimestamp: "Yesterday, 2:45 PM", quotedBody: "How does four o’clock sound?"
  )

  private static let draftMessage = MailMessage(
    id: "msg-10", senderName: "Ellis Reed", avatarColor: mailColor(0x316760),
    recipients: "Mira Bell", outgoingTo: MailRecipient(name: "Mira Bell", email: draft.to),
    savedDraft: draft,
    subject: draft.subject, timestamp: "8:14 AM", isTeamMember: true,
    mailbox: .drafts, label: .projects,
    lead: "Thursday at four works for us. I’ll bring the green tile so we can "
      + "hold it up against the brick in that afternoon light.",
    paragraph: "See you there,", quotedTimestamp: "Yesterday, 6:15 PM",
    quotedBody: "I should have the drawings in the morning. Are you free Thursday?"
  )

  private static let archive = MailMessage(
    id: "msg-11", senderName: "Eli Stone", avatarColor: mailColor(0x695D87),
    subject: "Courtyard planting schedule", timestamp: "May 12", mailbox: .archive,
    label: .projects,
    lead: "All the ferns have arrived, and the nursery found us a single white magnolia.",
    paragraph: "Here’s the *schedule* and the updated *plant list*.",
    quotedTimestamp: "May 9", quotedBody: "Any news from the nursery?"
  )
}
