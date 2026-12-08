import ArgumentParser
import Serena
import SerenaInspector
import SerenaTooling

struct StudioOptions: ParsableArguments, Sendable {
  @Flag(
    name: .customLong("live-git"),
    help: "Probe live local Git repository state and the SwiftNIO loopback health service."
  )
  var enableLiveServices = false

  @Option(
    name: .customLong("repo"),
    help: ArgumentHelp(
      "Git repository path probed in live mode (enables live services; default: .).",
      valueName: "path"
    )
  )
  var repoPath: String?

  mutating func validate() throws {
    if let repoPath, repoPath.isEmpty {
      throw ValidationError("--repo value must not be empty.")
    }
  }
}

@main
struct SerenaStudioApp: ToolingApp {
  typealias ExtraOptions = StudioOptions

  static let executableName = "serena-studio"
  static let abstract =
    "Serena Studio interactive workbench with live Git and SwiftNIO loopback telemetry."

  let knobs: InspectorKnobStore
  let gitSnapshot: StudioGitSnapshot
  let loopbackStatus: StudioLoopbackStatus

  init() {
    self.knobs = StudioKnobs.makeStore()
    self.gitSnapshot = .deterministicFixture()
    self.loopbackStatus = .deterministicFixture()
  }

  private init(
    knobs: InspectorKnobStore,
    gitSnapshot: StudioGitSnapshot,
    loopbackStatus: StudioLoopbackStatus
  ) {
    self.knobs = knobs
    self.gitSnapshot = gitSnapshot
    self.loopbackStatus = loopbackStatus
  }

  static func makeApp(
    options: StudioOptions,
    context: ToolingLaunchContext
  ) async throws -> Self {
    let knobs = StudioKnobs.makeStore()
    let shouldProbeLive =
      !context.args.showHelp && !context.args.listScenes
      && (options.enableLiveServices || options.repoPath != nil || context.isLiveWindowMode)

    let gitSnapshot: StudioGitSnapshot
    let loopbackStatus: StudioLoopbackStatus
    if shouldProbeLive {
      let targetRepo = options.repoPath ?? "."
      (gitSnapshot, loopbackStatus) = await SerenaLogging.withComponent("studio") { _ in
        let git = await StudioGitService.loadSnapshot(repoPath: targetRepo)
        let probe = await StudioLoopbackService.runSelfProbe(snapshot: git)
        return (git, probe)
      }
    } else {
      gitSnapshot = .deterministicFixture()
      loopbackStatus = .deterministicFixture()
    }
    return Self(knobs: knobs, gitSnapshot: gitSnapshot, loopbackStatus: loopbackStatus)
  }

  var body: some Scene {
    let knobs = self.knobs
    let git = self.gitSnapshot
    let loopback = self.loopbackStatus

    Window("Serena Studio", width: 1280, height: 800) {
      StudioView(
        model: StudioModel.preset(
          for: "default",
          knobStore: knobs,
          gitSnapshot: git,
          loopbackStatus: loopback
        )
      )
    }
    NamedScene(
      "diff-review",
      description:
        "Split Swift diff review with CodeTokenizer highlighting and repository status"
    ) {
      StudioView(
        model: StudioModel.preset(
          for: "diff-review",
          knobStore: knobs,
          gitSnapshot: git,
          loopbackStatus: loopback
        )
      )
    }
    NamedScene(
      "markdown-docs",
      description:
        "Streaming Markdown architecture runbook rendered with SerenaKit MarkdownView"
    ) {
      StudioView(
        model: StudioModel.preset(
          for: "markdown-docs",
          knobStore: knobs,
          gitSnapshot: git,
          loopbackStatus: loopback
        )
      )
    }
    NamedScene(
      "modal-command",
      description:
        "Centered ModalDialog command palette overlay with keyboard actions and active toasts"
    ) {
      StudioView(
        model: StudioModel.preset(
          for: "modal-command",
          knobStore: knobs,
          gitSnapshot: git,
          loopbackStatus: loopback
        )
      )
    }
  }

  func formatSummary(for result: AppRunResult) -> String? {
    let sceneLabel = result.sceneName ?? "default"
    let knobIDs = knobs.list().map(\.id).joined(separator: ", ")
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
