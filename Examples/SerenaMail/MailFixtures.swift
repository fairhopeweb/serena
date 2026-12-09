import Serena

/// Curated desktop-grade inbox thread fixtures for `serena-mail`.
enum MailFixtures {
  static func allMessages() -> [MailMessage] {
    [
      metalResizeMessage(),
      squircleTokensMessage(),
      linuxMuslMessage(),
      layoutCacheMessage(),
      a11yAuditMessage(),
      packagingDryRunMessage(),
      swiftForumsMessage(),
      launchDraftMessage(),
    ]
  }

  private static func metalResizeMessage() -> MailMessage {
    MailMessage(
      id: "msg-1",
      senderName: "Elena Rostova",
      senderEmail: "elena@example.com",
      senderInitials: "ER",
      avatarColor: .srgb(red: 0.24, green: 0.54, blue: 0.98),
      recipients: "Avery Park, Core Rendering Team",
      subject: "SerenaMetal 120 Hz Live Resize Sign-Off",
      preview:
        "Attached the Architecture RFC and Metal frame trace. Zero tear across corner drags.",
      timestamp: "10:42 AM",
      fullTimestamp: "Today at 10:42 AM",
      isUnread: true,
      isStarred: true,
      isTeamMember: true,
      mailbox: .inbox,
      labels: [.engineering, .releases],
      threadCount: 3,
      leadParagraph:
        "Hey Avery — we just wrapped the 120 Hz live-resize soak on macOS 27.2 with "
        + "presentsWithTransaction enabled on CAMetalLayer and SDL_AddEventWatch keeping layout "
        + "synchronized during modal corner drags.",
      linkedParagraphPrefix: "You can inspect the full solver breakdown in ",
      linkedLabel: "Architecture RFC #15",
      linkedURL: "https://serena.dev/rfcs/15-desktop-fidelity",
      linkedParagraphMiddle: " and compare the frame timings inside ",
      secondLinkLabel: "Metal Frame Trace Report",
      secondLinkURL: "https://serena.dev/traces/metal-live-resize",
      linkedParagraphSuffix: " before we cut the v0.3 milestone tag tonight.",
      closingParagraph:
        "Both portal-routed Picker(.menu) overlays and global outset focus rings passed the full "
        + "Tab traversal audit with zero clipped popups and zero steady-frame allocations.",
      attachments: [
        MailAttachment(
          id: "att-rfc",
          filename: "Architecture-RFC.pdf",
          sizeLabel: "2.4 MB",
          kindLabel: "PDF Document",
          symbolName: "doc.text",
          accentColor: .srgb(red: 0.92, green: 0.34, blue: 0.32)
        ),
        MailAttachment(
          id: "att-trace",
          filename: "Metal-Frame-Trace.png",
          sizeLabel: "1.8 MB",
          kindLabel: "PNG Capture",
          symbolName: "photo",
          accentColor: .srgb(red: 0.25, green: 0.58, blue: 0.98)
        ),
      ],
      quotedSender: "Avery Park <avery@example.com>",
      quotedTimestamp: "Today at 9:15 AM",
      quotedBody:
        "Can we confirm zero-retry frame-0 convergence on CustomLayout and ViewThatFits before "
        + "merging the flagship replicas?"
    )
  }

  private static func squircleTokensMessage() -> MailMessage {
    MailMessage(
      id: "msg-2",
      senderName: "Marcus Vance",
      senderEmail: "marcus@example.com",
      senderInitials: "MV",
      avatarColor: .srgb(red: 0.58, green: 0.40, blue: 0.96),
      recipients: "Avery Park, Design Systems",
      subject: "Continuous squircle icon badges & OKLab contrast tokens",
      preview:
        "Updated the System Settings 20x20 badge palette and verified APCA readability in Light.",
      timestamp: "9:18 AM",
      fullTimestamp: "Today at 9:18 AM",
      isUnread: true,
      isStarred: false,
      isTeamMember: true,
      mailbox: .inbox,
      labels: [.design],
      threadCount: 2,
      leadParagraph:
        "Finished dialing in continuous squircle geometry (cornerRadius: 5, style: .continuous) "
        + "across the System Settings sidebar badges and light-mode card borders.",
      linkedParagraphPrefix: "Compare the contrast tables in ",
      linkedLabel: "OKLab Contrast Spec",
      linkedURL: "https://serena.dev/design/oklab-tokens",
      linkedParagraphMiddle: " and review the optical stroke curves in ",
      secondLinkLabel: "Symbol Metrics Guide",
      secondLinkURL: "https://serena.dev/design/symbol-metrics",
      linkedParagraphSuffix: ".",
      closingParagraph:
        "All 11 sidebar categories hit >= 4.5:1 foreground contrast with crisp 1pt inset dividers.",
      attachments: [
        MailAttachment(
          id: "att-tokens",
          filename: "OKLab-Palette-Audit.pdf",
          sizeLabel: "890 KB",
          kindLabel: "PDF Spec",
          symbolName: "doc.text",
          accentColor: .srgb(red: 0.68, green: 0.42, blue: 0.96)
        )
      ],
      quotedSender: "Elena Rostova <elena@example.com>",
      quotedTimestamp: "Yesterday at 6:40 PM",
      quotedBody: "Let's keep the sidebar badge icons at 11pt crisp white stroke inside 20x20."
    )
  }

  private static func linuxMuslMessage() -> MailMessage {
    MailMessage(
      id: "msg-3",
      senderName: "Kenji Takahashi",
      senderEmail: "kenji@example.com",
      senderInitials: "KT",
      avatarColor: .srgb(red: 0.18, green: 0.72, blue: 0.54),
      recipients: "Avery Park, Release Engineering",
      subject: "Linux swift:6.4 musl static cross-compile & Lavapipe CI green",
      preview:
        "Every target compiles cleanly with -strict-memory-safety and zero musl warnings.",
      timestamp: "8:05 AM",
      fullTimestamp: "Today at 8:05 AM",
      isUnread: true,
      isStarred: false,
      isTeamMember: true,
      mailbox: .inbox,
      labels: [.engineering, .vercel],
      threadCount: 4,
      leadParagraph:
        "Verified the aarch64-swift-linux-musl cross-compile matrix alongside Vulkan Lavapipe "
        + "headless GPU runs. Differential pixel parity against SerenaRef holds at delta <= 1.",
      linkedParagraphPrefix: "Build logs are archived at ",
      linkedLabel: "CI Workflow Run #1428",
      linkedURL: "https://serena.dev/ci/runs/1428",
      linkedParagraphMiddle: " alongside the binary size diff in ",
      secondLinkLabel: "Musl Size Report",
      secondLinkURL: "https://serena.dev/ci/musl-size",
      linkedParagraphSuffix: ".",
      closingParagraph:
        "Ready to land the flagship reference apps and publish the updated screenshots.",
      attachments: [
        MailAttachment(
          id: "att-ci",
          filename: "Lavapipe-Parity-Log.txt",
          sizeLabel: "142 KB",
          kindLabel: "CI Artifact",
          symbolName: "doc.text",
          accentColor: .srgb(red: 0.20, green: 0.74, blue: 0.55)
        )
      ],
      quotedSender: "Avery Park <avery@example.com>",
      quotedTimestamp: "Yesterday at 5:12 PM",
      quotedBody: "Please double-check FoundationEssentials guards on Linux musl."
    )
  }

  private static func layoutCacheMessage() -> MailMessage {
    MailMessage(
      id: "msg-4",
      senderName: "Sophia Lindqvist",
      senderEmail: "sophia@example.com",
      senderInitials: "SL",
      avatarColor: .srgb(red: 0.94, green: 0.45, blue: 0.28),
      recipients: "Avery Park, Layout Guild",
      subject: "Taffy 0.15 parity suite & 9-slot MeasureCacheRing benchmarks",
      preview:
        "Clean siblings stay 100% cache-hot on 1pt parent resizes, cutting steady layout by 4.2x.",
      timestamp: "Yesterday",
      fullTimestamp: "Yesterday at 4:27 PM",
      isUnread: true,
      isStarred: true,
      isTeamMember: true,
      mailbox: .inbox,
      labels: [.engineering],
      threadCount: 2,
      leadParagraph:
        "Ported aspect_tests, fit_content_tests, and grid_tests into SerenaLayoutTests. The 9-slot "
        + "second-chance cache preserves sibling entries whenever known dimensions are definite.",
      linkedParagraphPrefix: "Full flamegraphs are posted in ",
      linkedLabel: "Layout Benchmark Deck",
      linkedURL: "https://serena.dev/perf/layout-cache",
      linkedParagraphMiddle: " and tracked under ",
      secondLinkLabel: "Phase 31 Closure",
      secondLinkURL: "https://serena.dev/milestones/phase-31",
      linkedParagraphSuffix: ".",
      closingParagraph:
        "Text baseline alignment (firstTextBaseline / lastTextBaseline) is verified across runs.",
      attachments: [
        MailAttachment(
          id: "att-bench",
          filename: "Layout-Cache-Profile.png",
          sizeLabel: "940 KB",
          kindLabel: "PNG Chart",
          symbolName: "photo",
          accentColor: .srgb(red: 0.94, green: 0.52, blue: 0.24)
        )
      ],
      quotedSender: "Kenji Takahashi <kenji@example.com>",
      quotedTimestamp: "Yesterday at 2:00 PM",
      quotedBody: "Does RTL mirroring cover CSS Grid auto-placement as well?"
    )
  }
}

extension MailFixtures {
  private static func a11yAuditMessage() -> MailMessage {
    MailMessage(
      id: "msg-5",
      senderName: "Devon Brooks",
      senderEmail: "devon@example.com",
      senderInitials: "DB",
      avatarColor: .srgb(red: 0.26, green: 0.68, blue: 0.88),
      recipients: "Avery Park",
      subject: "Accessibility & VoiceOver tree audit for NavigationSplitView",
      preview:
        "Split dividers, disclosure chevrons, and portal menus expose clean AccessKit roles.",
      timestamp: "Yesterday",
      fullTimestamp: "Yesterday at 1:14 PM",
      isUnread: false,
      isStarred: false,
      isTeamMember: true,
      mailbox: .inbox,
      labels: [.design, .releases],
      threadCount: 1,
      leadParagraph:
        "Ran the full Tab / Shift+Tab / Arrow key audit across SerenaMail and SerenaSettings. "
        + "Outset focus rings stay crisp over dark cards and light grouped forms alike.",
      linkedParagraphPrefix: "Review the checklist at ",
      linkedLabel: "A11y Audit Matrix",
      linkedURL: "https://serena.dev/a11y/phase-34",
      linkedParagraphMiddle: " and sample JSON tree in ",
      secondLinkLabel: "Semantic Tree Dump",
      secondLinkURL: "https://serena.dev/a11y/tree-dump",
      linkedParagraphSuffix: ".",
      closingParagraph: "No blockers remaining from the accessibility review.",
      attachments: [
        MailAttachment(
          id: "att-a11y",
          filename: "A11y-Tree-Audit.pdf",
          sizeLabel: "512 KB",
          kindLabel: "PDF Report",
          symbolName: "doc.text",
          accentColor: .srgb(red: 0.26, green: 0.68, blue: 0.88)
        )
      ],
      quotedSender: "Avery Park <avery@example.com>",
      quotedTimestamp: "Yesterday at 11:02 AM",
      quotedBody: "Let's make sure DisclosureGroup and Picker(.menu) both participate in Tab."
    )
  }

  private static func packagingDryRunMessage() -> MailMessage {
    MailMessage(
      id: "msg-6",
      senderName: "Priya Nair",
      senderEmail: "priya@example.com",
      senderInitials: "PN",
      avatarColor: .srgb(red: 0.88, green: 0.36, blue: 0.62),
      recipients: "Avery Park, Swift Team",
      subject: "Packaging serena-mail.app & notarized DMG dry run",
      preview:
        "Zero AppKit/SwiftUI links in otool -L audit; Retina .icns synthesized in pure Swift.",
      timestamp: "Mon",
      fullTimestamp: "Monday at 3:50 PM",
      isUnread: false,
      isStarred: false,
      isTeamMember: true,
      mailbox: .inbox,
      labels: [.vercel, .releases],
      threadCount: 2,
      leadParagraph:
        "Completed the standalone bundle dry run via swift package serena --product serena-mail. "
        + "The stripped arm64 Release bundle launches in under 42 ms cold.",
      linkedParagraphPrefix: "Inspect the bundle manifest at ",
      linkedLabel: "Packaging Report",
      linkedURL: "https://serena.dev/packaging/v03",
      linkedParagraphMiddle: " and symbol audit in ",
      secondLinkLabel: "otool Purity Check",
      secondLinkURL: "https://serena.dev/packaging/otool",
      linkedParagraphSuffix: ".",
      closingParagraph: "DMG layout and Linux AppImage artifacts are both ready to ship.",
      attachments: [
        MailAttachment(
          id: "att-pkg",
          filename: "Bundle-Purity-Audit.pdf",
          sizeLabel: "620 KB",
          kindLabel: "PDF Audit",
          symbolName: "doc.text",
          accentColor: .srgb(red: 0.88, green: 0.36, blue: 0.62)
        )
      ],
      quotedSender: "Priya Nair <priya@example.com>",
      quotedTimestamp: "Monday at 11:30 AM",
      quotedBody: "Starting the arm64 DMG synthesis pass now."
    )
  }

  private static func swiftForumsMessage() -> MailMessage {
    MailMessage(
      id: "msg-7",
      senderName: "Swift Forums Digest",
      senderEmail: "digest@example.com",
      senderInitials: "SF",
      avatarColor: .srgb(red: 0.94, green: 0.42, blue: 0.22),
      recipients: "Avery Park",
      subject: "SE-0527 UniqueArray & Span performance notes in Swift 6.4",
      preview:
        "Weekly summary covering noncopyable arenas, inline arrays, and strict memory safety.",
      timestamp: "Sun",
      fullTimestamp: "Sunday at 6:00 PM",
      isUnread: false,
      isStarred: false,
      isTeamMember: false,
      mailbox: .inbox,
      labels: [.engineering],
      threadCount: 1,
      leadParagraph:
        "Highlights from this week's Swift Evolution discussions on zero-ARC containers.",
      linkedParagraphPrefix: "Read the full thread on ",
      linkedLabel: "Swift Forums",
      linkedURL: "https://forums.swift.org/c/evolution",
      linkedParagraphMiddle: " and check ",
      secondLinkLabel: "Swift 6.4 Release Notes",
      secondLinkURL: "https://swift.org/blog",
      linkedParagraphSuffix: ".",
      closingParagraph: "No attachments included in digest summaries.",
      attachments: [],
      quotedSender: "Swift Evolution Bot",
      quotedTimestamp: "Last week",
      quotedBody: "Previous weekly digest archived."
    )
  }

  private static func launchDraftMessage() -> MailMessage {
    MailMessage(
      id: "msg-8",
      senderName: "Avery Park",
      senderEmail: "avery@example.com",
      senderInitials: "AB",
      avatarColor: .srgb(red: 0.30, green: 0.52, blue: 0.95),
      recipients: "team@example.com",
      subject: "Draft: Serena v0.3 Desktop Fidelity Launch Post",
      preview:
        "Walkthrough showcasing Mimestream Mail and System Settings on native Metal & Vulkan.",
      timestamp: "Draft",
      fullTimestamp: "Saved 15 minutes ago",
      isUnread: false,
      isStarred: false,
      isTeamMember: true,
      mailbox: .drafts,
      labels: [.releases, .vercel],
      threadCount: 1,
      leadParagraph:
        "Serena now ships full Taffy-grade Flexbox/Grid parity, native unified titlebars, "
        + "tear-free Metal live resize, and desktop Form/List controls.",
      linkedParagraphPrefix: "Preview the blog staging URL at ",
      linkedLabel: "Staging Draft",
      linkedURL: "https://serena.dev/blog/desktop-fidelity",
      linkedParagraphMiddle: " and review assets in ",
      secondLinkLabel: "Screenshot Gallery",
      secondLinkURL: "https://serena.dev/gallery",
      linkedParagraphSuffix: ".",
      closingParagraph: "Ready for final copy edit.",
      attachments: [],
      quotedSender: "Avery Park",
      quotedTimestamp: "Yesterday",
      quotedBody: "Outline notes for Phases 31-34."
    )
  }
}
