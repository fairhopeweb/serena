import Serena
import SerenaCode

/// Curated repository file content (source + diff hunks) rendered in `SerenaStudio`.
struct StudioFileDocument: Identifiable, Sendable, Equatable {
  let id: String
  let path: String
  let displayName: String
  let folder: String
  let language: CodeLanguage
  let statusBadge: String
  let addedLines: Int
  let removedLines: Int
  let highlightedLines: Set<Int>
  let sourceLines: [String]
  let diffLines: [DiffLine]
}

/// Deterministic Swift source, diff hunk, and streaming Markdown fixtures for `SerenaStudio`.
enum StudioFixtures {
  static let defaultFileID = "split-diff"

  static let files: [StudioFileDocument] = Self.kitFiles + Self.coreAndStudioFiles

  private static let kitFiles: [StudioFileDocument] = [
    StudioFileDocument(
      id: "split-diff",
      path: "Sources/SerenaCode/CodeAndDiffViews+Diff.swift",
      displayName: "DiffViews.swift",
      folder: "SerenaCode",
      language: .swift,
      statusBadge: "M",
      addedLines: 42,
      removedLines: 9,
      highlightedLines: [4, 7, 11],
      sourceLines: [
        "public struct SplitDiffView: View {",
        "  public let lines: [DiffLine]",
        "  public let language: CodeLanguage",
        "  public let mode: DiffMode",
        "  public let fontSize: Float",
        "",
        "  public static func buildSplitRows(",
        "    from lines: [DiffLine]",
        "  ) -> [SplitDiffRow] {",
        "    var rows: [SplitDiffRow] = []",
        "    var idx = 0",
        "    while idx < lines.count {",
        "      let line = lines[idx]",
        "      switch line.kind {",
        "      case .hunkHeader:",
        "        rows.append(hunkRow(line))",
        "        idx += 1",
        "      case .context:",
        "        rows.append(contextRow(line))",
        "        idx += 1",
        "      case .removed, .added:",
        "        idx = pairChanges(lines, idx)",
        "      }",
        "    }",
        "    return rows",
        "  }",
        "}",
      ],
      diffLines: [
        DiffLine(
          id: "sd-h1",
          kind: .hunkHeader,
          text: "@@ -110,8 +110,11 @@ buildSplitRows"
        ),
        DiffLine(
          id: "sd-c1",
          kind: .context,
          oldLineNumber: 110,
          newLineNumber: 110,
          text: "var rows: [Row] = []"
        ),
        DiffLine(
          id: "sd-c2",
          kind: .context,
          oldLineNumber: 111,
          newLineNumber: 111,
          text: "var idx = 0"
        ),
        DiffLine(
          id: "sd-r1",
          kind: .removed,
          oldLineNumber: 112,
          text: "let toks = [line.text]"
        ),
        DiffLine(
          id: "sd-a1",
          kind: .added,
          newLineNumber: 112,
          text: "let toks = tokenize("
        ),
        DiffLine(
          id: "sd-a2",
          kind: .added,
          newLineNumber: 113,
          text: "  line.text, .swift)"
        ),
        DiffLine(
          id: "sd-c3",
          kind: .context,
          oldLineNumber: 113,
          newLineNumber: 114,
          text: "while idx < n {"
        ),
        DiffLine(
          id: "sd-r2",
          kind: .removed,
          oldLineNumber: 114,
          text: "  let k = rem.count"
        ),
        DiffLine(
          id: "sd-a3",
          kind: .added,
          newLineNumber: 115,
          text: "  let k = max(r, a)"
        ),
        DiffLine(
          id: "sd-a4",
          kind: .added,
          newLineNumber: 116,
          text: "  emitPairs(k, &rows)"
        ),
        DiffLine(
          id: "sd-c4",
          kind: .context,
          oldLineNumber: 115,
          newLineNumber: 117,
          text: "}"
        ),
        DiffLine(
          id: "sd-h2",
          kind: .hunkHeader,
          text: "@@ -154,5 +158,7 @@ SplitDiffView.body"
        ),
        DiffLine(
          id: "sd-c5",
          kind: .context,
          oldLineNumber: 154,
          newLineNumber: 158,
          text: "let pal = syntax(theme)"
        ),
        DiffLine(
          id: "sd-r3",
          kind: .removed,
          oldLineNumber: 155,
          text: "let f = theme.mono"
        ),
        DiffLine(
          id: "sd-a5",
          kind: .added,
          newLineNumber: 159,
          text: "let f = TextStyle("
        ),
        DiffLine(
          id: "sd-a6",
          kind: .added,
          newLineNumber: 160,
          text: "  \"JetBrains Mono\")"
        ),
        DiffLine(
          id: "sd-c6",
          kind: .context,
          oldLineNumber: 156,
          newLineNumber: 161,
          text: "return renderBody(f)"
        ),
      ]
    ),
    StudioFileDocument(
      id: "markdown-view",
      path: "Sources/SerenaMarkdown/MarkdownView.swift",
      displayName: "MarkdownView.swift",
      folder: "SerenaMarkdown",
      language: .swift,
      statusBadge: "M",
      addedLines: 28,
      removedLines: 4,
      highlightedLines: [3, 9, 13],
      sourceLines: [
        "public struct MarkdownView: View {",
        "  public let blocks: [MarkdownBlock]",
        "  public let onOpenLink: LinkAction?",
        "",
        "  public init(_ source: String) {",
        "    self.blocks = MarkdownParser.parse(source)",
        "    self.onOpenLink = nil",
        "  }",
        "",
        "  @Environment(\\.theme) private var theme",
        "",
        "  public var body: some View {",
        "    VStack(spacing: theme.spacing.sm) {",
        "      ForEach(0..<blocks.count, id: \\.self) { i in",
        "        blockView(blocks[i], idx: i)",
        "      }",
        "    }",
        "    .accessibilityRole(.group)",
        "    .accessibilityLabel(\"Markdown\")",
        "  }",
        "}",
      ],
      diffLines: [
        DiffLine(
          id: "md-h1",
          kind: .hunkHeader,
          text: "@@ -76,5 +76,7 @@ MarkdownParser.parse"
        ),
        DiffLine(
          id: "md-c1",
          kind: .context,
          oldLineNumber: 76,
          newLineNumber: 76,
          text: "for line in lines {"
        ),
        DiffLine(
          id: "md-c2",
          kind: .context,
          oldLineNumber: 77,
          newLineNumber: 77,
          text: "  consume(line, &acc)"
        ),
        DiffLine(
          id: "md-r1",
          kind: .removed,
          oldLineNumber: 79,
          text: "// drop open fence"
        ),
        DiffLine(
          id: "md-a1",
          kind: .added,
          newLineNumber: 79,
          text: "if acc.inFence {"
        ),
        DiffLine(
          id: "md-a2",
          kind: .added,
          newLineNumber: 80,
          text: "  acc.finishFence()"
        ),
        DiffLine(
          id: "md-c3",
          kind: .context,
          oldLineNumber: 80,
          newLineNumber: 81,
          text: "return acc.blocks"
        ),
      ]
    ),
  ]
}

extension StudioFixtures {
  private static let coreAndStudioFiles: [StudioFileDocument] = [
    StudioFileDocument(
      id: "gpu-renderer",
      path: "Sources/SerenaGPU/WebGPURenderer.swift",
      displayName: "GPURenderer.swift",
      folder: "SerenaGPU",
      language: .swift,
      statusBadge: "M",
      addedLines: 19,
      removedLines: 6,
      highlightedLines: [5, 9],
      sourceLines: [
        "public final class WebGPURenderer {",
        "  public let format: TextureFormat",
        "  public var pool: StagingPool",
        "",
        "  public func encode(_ commit: SceneCommit) {",
        "    let damage = DamagePlanner.compute(commit)",
        "    guard !damage.isEmpty else { return }",
        "    let plan = LayerPlanner.plan(commit)",
        "    uploadInstances(commit, pool: &pool)",
        "    submitPass(plan: plan, damage: damage)",
        "  }",
        "}",
      ],
      diffLines: [
        DiffLine(
          id: "gpu-h1",
          kind: .hunkHeader,
          text: "@@ -48,4 +48,6 @@ encodeFrame"
        ),
        DiffLine(
          id: "gpu-c1",
          kind: .context,
          oldLineNumber: 48,
          newLineNumber: 48,
          text: "let dmg = compute(c)"
        ),
        DiffLine(
          id: "gpu-r1",
          kind: .removed,
          oldLineNumber: 49,
          text: "uploadFull(c)"
        ),
        DiffLine(
          id: "gpu-a1",
          kind: .added,
          newLineNumber: 49,
          text: "guard !dmg.isEmpty"
        ),
        DiffLine(
          id: "gpu-a2",
          kind: .added,
          newLineNumber: 50,
          text: "uploadDirty(dmg)"
        ),
        DiffLine(
          id: "gpu-c2",
          kind: .context,
          oldLineNumber: 50,
          newLineNumber: 51,
          text: "submitPass(plan)"
        ),
      ]
    ),
    StudioFileDocument(
      id: "inspector-server",
      path: "Sources/SerenaInspector/InspectorServer.swift",
      displayName: "Inspector.swift",
      folder: "SerenaInspector",
      language: .swift,
      statusBadge: "M",
      addedLines: 15,
      removedLines: 3,
      highlightedLines: [4, 7],
      sourceLines: [
        "public final class InspectorServer: Service {",
        "  public let transport: InspectorTransport",
        "  private let group: any EventLoopGroup",
        "",
        "  public func run() async throws {",
        "    let srv = try await bindServerChannel()",
        "    publishBoundAddress(srv.localAddress)",
        "    try await serveUntilShutdown(srv)",
        "  }",
        "}",
      ],
      diffLines: [
        DiffLine(
          id: "ins-h1",
          kind: .hunkHeader,
          text: "@@ -169,4 +169,6 @@ InspectorServer.run"
        ),
        DiffLine(
          id: "ins-c1",
          kind: .context,
          oldLineNumber: 169,
          newLineNumber: 169,
          text: "let srv = try bind()"
        ),
        DiffLine(
          id: "ins-r1",
          kind: .removed,
          oldLineNumber: 170,
          text: "try await loop(srv)"
        ),
        DiffLine(
          id: "ins-a1",
          kind: .added,
          newLineNumber: 170,
          text: "publishAddress(addr)"
        ),
        DiffLine(
          id: "ins-a2",
          kind: .added,
          newLineNumber: 171,
          text: "try await serve(srv)"
        ),
        DiffLine(
          id: "ins-c2",
          kind: .context,
          oldLineNumber: 171,
          newLineNumber: 172,
          text: "cleanupSocket()"
        ),
      ]
    ),
    StudioFileDocument(
      id: "studio-services",
      path: "Examples/SerenaStudio/StudioServices.swift",
      displayName: "StudioServices.swift",
      folder: "SerenaStudio",
      language: .swift,
      statusBadge: "A",
      addedLines: 184,
      removedLines: 0,
      highlightedLines: [2, 6, 11],
      sourceLines: [
        "enum StudioGitService {",
        "  static func loadSnapshot(",
        "    repoPath: String = \".\"",
        "  ) async -> StudioGitSnapshot {",
        "    let head = await runGit([\"rev-parse\"])",
        "    let status = await runGit([\"status\"])",
        "    let log = await runGit([\"log\", \"-n\", \"10\"])",
        "    return parse(head, status, log)",
        "  }",
        "}",
        "",
        "final class StudioLoopbackService: Sendable {",
        "  static func runSelfProbe(",
        "    snapshot: StudioGitSnapshot",
        "  ) async -> StudioLoopbackStatus {",
        "    let srv = try await start(snapshot)",
        "    let res = try await probe(srv.boundPort)",
        "    await srv.shutdown()",
        "    return res",
        "  }",
        "}",
      ],
      diffLines: [
        DiffLine(
          id: "st-h1",
          kind: .hunkHeader,
          text: "@@ -0,0 +1,8 @@ StudioServices.swift"
        ),
        DiffLine(
          id: "st-a1",
          kind: .added,
          newLineNumber: 1,
          text: "import NIOCore"
        ),
        DiffLine(
          id: "st-a2",
          kind: .added,
          newLineNumber: 2,
          text: "import NIOPosix"
        ),
        DiffLine(
          id: "st-a3",
          kind: .added,
          newLineNumber: 3,
          text: "import Subprocess"
        ),
        DiffLine(
          id: "st-a4",
          kind: .added,
          newLineNumber: 5,
          text: "let srv = try start()"
        ),
        DiffLine(
          id: "st-a5",
          kind: .added,
          newLineNumber: 6,
          text: "let res = try probe()"
        ),
      ]
    ),
  ]

  static let fallbackFile = Self.files[0]

  /// Streaming Markdown runbook sections rendered progressively in `MarkdownView`.
  static let markdownChunks: [String] = [
    """
    # SerenaStudio Architecture Runbook

    Powered by `SerenaCode`, `SerenaMarkdown`, `Inter v4.1`, and `JetBrains Mono` under Swift 6.4.

    > Zero legacy Apple frameworks: pure NIOPosix loopback HTTP and Subprocess 1.0 Git.

    ## Architecture Guarantees

    - Surgical SE-0506 `ObservedSubtree` boundaries isolate each workbench pane
    - Virtualized `List` streams 50,000 events with O(1) realized rows
    1. Run `serena-studio --live-git` to probe local Git and loopback HTTP/1.1
    2. Tune live knobs `studio.sidebarRatio` and `studio.fontSize` via [Docs](https://serena.dev)

    ---

    ```mermaid
    flowchart LR
      App[AppActor] --> Commit[SceneCommit]
      Commit --> GPU[RenderActor]
    ```

    ```swift
    let git = await StudioGitService.load()
    let probe = await loopback.probe()
    let view = SplitDiffView(lines: hunks)
    ```
    """,
    """

    ## Live Streaming Append

    - Linear O(n) `MarkdownParser` safely closes partial fenced code blocks
    - Lock-free `Live<Float>` tracks 120 Hz frame budget under 8.3ms
    """,
  ]
}
