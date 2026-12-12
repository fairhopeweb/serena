import Serena
import SerenaAppTooling
import SerenaInspector

struct StudioOptions: ToolingExtraOptions, Sendable {
  var enableLiveServices = false
  var repoPath: String?

  static let helpLines: [String] = [
    "  --live-git                 Probe live local Git repo and SwiftNIO loopback health service.",
    "  --repo <path>              Review unstaged changes in a local Git repository.",
  ]

  func repository(isLiveWindowMode: Bool) -> String? {
    repoPath ?? (isLiveWindowMode || enableLiveServices ? "." : nil)
  }

  static func parse(
    extraArguments: [String]
  ) throws(CLIArgsError) -> ToolingExtraParseResult<Self> {
    var options = Self()
    var index = 0
    while index < extraArguments.count {
      let token = extraArguments[index]
      if token == "--live-git" {
        options.enableLiveServices = true
        index += 1
      } else if token == "--repo" {
        guard index + 1 < extraArguments.count else {
          throw .missingValue(flag: "--repo")
        }
        let value = extraArguments[index + 1]
        guard !value.isEmpty else {
          throw .invalidArgument("--repo value must not be empty.")
        }
        options.repoPath = value
        index += 2
      } else if token.hasPrefix("--repo=") {
        let value = String(token.dropFirst("--repo=".count))
        guard !value.isEmpty else {
          throw .invalidArgument("--repo value must not be empty.")
        }
        options.repoPath = value
        index += 1
      } else if token.hasPrefix("-") {
        throw .unknownFlag(token)
      } else {
        throw .unexpectedPositionalArgument(token)
      }
    }
    return .parsed(options)
  }
}

@main
struct SerenaStudioApp: ToolingApp {
  typealias ExtraOptions = StudioOptions

  static let executableName = "serena-studio"
  static let abstract =
    "Serena Studio interactive workbench with live Git and SwiftNIO loopback telemetry."

  let knobs = StudioKnobs.makeStore()
  let telemetry: StudioTelemetry
  let review: StudioReview?
  private let supportsInspector: Bool

  init() {
    self.init(telemetry: StudioTelemetry(repoPath: nil))
  }

  init(telemetry: StudioTelemetry, review: StudioReview? = nil, supportsInspector: Bool = true) {
    self.telemetry = telemetry
    self.review = review
    self.supportsInspector = supportsInspector
  }

  static func makeApp(
    options: StudioOptions,
    context: ToolingLaunchContext
  ) throws -> Self {
    guard !context.args.showHelp, !context.args.listScenes else { return Self() }
    let scene = context.args.scene ?? "default"
    if let path = options.repoPath, scene == "default" || scene == "diff-review" {
      return Self(
        telemetry: StudioTelemetry(repoPath: nil), review: StudioReview(path: path),
        supportsInspector: context.args.scene == nil
      )
    }
    let repo = options.repository(isLiveWindowMode: context.isLiveWindowMode)
    return Self(telemetry: StudioTelemetry(repoPath: repo))
  }

  static func makeHeadlessApp(
    options: StudioOptions,
    context: ToolingLaunchContext
  ) async throws -> Self {
    let app = try makeApp(options: options, context: context)
    if let review = app.review {
      await review.loadIfNeeded(for: review.attempt)
    } else {
      await app.telemetry.loadIfNeeded()
    }
    return app
  }

  @ViewBuilder
  private func workbench(for scene: String) -> some View {
    if let review, scene == "default" || scene == "diff-review" {
      StudioReviewView(review: review, supportsInspector: supportsInspector)
    } else {
      StudioView(model: StudioModel.preset(for: scene, knobStore: knobs, telemetry: telemetry))
    }
  }

  var body: some Scene {
    Window("Serena Studio", width: 1280, height: 800) {
      workbench(for: "default")
    }
    .windowMinSize(width: 760, height: 400)
    if let review, supportsInspector {
      Window("Review inspector", id: "review-inspector", width: 540, height: 360) {
        StudioReviewInspector(review: review)
      }
      .windowAutoOpen(false)
    }
    NamedScene(
      "diff-review",
      description:
        "Split Swift diff review with CodeTokenizer highlighting and repository status"
    ) {
      workbench(for: "diff-review")
    }
    NamedScene(
      "markdown-docs",
      description:
        "Streaming Markdown architecture runbook rendered with SerenaMarkdown and SerenaMermaid"
    ) {
      workbench(for: "markdown-docs")
    }
    NamedScene(
      "modal-command",
      description:
        "Centered sheet command palette overlay with keyboard actions and active toasts"
    ) {
      workbench(for: "modal-command")
    }
  }

  func formatSummary(for result: AppRunResult) -> String? {
    if let review { return "Git review: \(review.path) · \(review.summary)" }
    let sceneLabel = result.sceneName ?? "default"
    let knobIDs = knobs.list().map(\.id).joined(separator: ", ")
    let gitSnapshot = telemetry.gitSnapshot
    let loopbackStatus = telemetry.loopbackStatus
    let gitMode = gitSnapshot.isLive ? "live" : "fixture"
    let probeMode = loopbackStatus.isLiveProbe ? "live" : "fixture"
    var lines = [
      "serena-studio completed (scene: \(sceneLabel), knobs: [\(knobIDs)])",
      "git: \(gitSnapshot.repoName)@\(gitSnapshot.branch) (\(gitMode), "
        + "\(gitSnapshot.changes.count) changes, \(gitSnapshot.recentCommits.count) commits)",
      "loopback: \(loopbackStatus.endpoint) HTTP \(loopbackStatus.statusCode) "
        + "(\(loopbackStatus.formattedLatency), \(probeMode))",
    ]
    if !result.writtenFiles.isEmpty {
      lines.append("artifacts: \(result.writtenFiles.joined(separator: ", "))")
    }
    if result.traceFrameCount > 0 {
      let hitchStatus = result.traceHasHitch == true ? "hitch" : "clean"
      lines.append("trace: \(result.traceFrameCount) frames (\(hitchStatus))")
    }
    if result.appliedHotTokens {
      lines.append("hot-tokens: applied")
    }
    return lines.joined(separator: "\n")
  }
}
