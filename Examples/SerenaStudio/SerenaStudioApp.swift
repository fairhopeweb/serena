import ArgumentParser
import Logging
import Serena
import SerenaInspector
import SerenaTooling

@main
struct SerenaStudioApp: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "serena-studio",
    abstract: "Serena Studio interactive workbench with live Git and SwiftNIO loopback telemetry."
  )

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

  @OptionGroup
  var launch: SerenaLaunchOptions

  mutating func validate() throws {
    if let repoPath, repoPath.isEmpty {
      throw ValidationError("--repo value must not be empty.")
    }
  }

  mutating func run() throws {
    let cliArgs: CLIArgs
    do {
      cliArgs = try launch.toCLIArgs()
    } catch {
      throw ValidationError(error.description)
    }

    SerenaLogging.bootstrapStandardError(defaultLevel: cliArgs.logLevel)

    let knobs = StudioKnobs.makeStore()
    let shouldProbeLive = Self.shouldRunLiveBackends(
      args: cliArgs,
      enableLiveServices: enableLiveServices || repoPath != nil
    )

    let (gitSnapshot, loopbackStatus): (StudioGitSnapshot, StudioLoopbackStatus)
    if shouldProbeLive {
      let targetRepo = repoPath ?? "."
      (gitSnapshot, loopbackStatus) = SerenaAppRunner.runStartupStep {
        await SerenaLogging.withComponent("studio") { _ in
          let git = await StudioGitService.loadSnapshot(repoPath: targetRepo)
          let probe = await StudioLoopbackService.runSelfProbe(snapshot: git)
          return (git, probe)
        }
      }
    } else {
      gitSnapshot = .deterministicFixture()
      loopbackStatus = .deterministicFixture()
    }

    let scenes = Self.makeScenes(
      knobs: knobs,
      gitSnapshot: gitSnapshot,
      loopbackStatus: loopbackStatus
    )
    do {
      let result = try SerenaAppRunner.launch(
        appName: "serena-studio",
        description: Self.configuration.abstract,
        scenes: scenes,
        knobStore: knobs,
        args: cliArgs
      )
      Self.printSummary(
        result,
        knobs: knobs,
        gitSnapshot: gitSnapshot,
        loopbackStatus: loopbackStatus
      )
      if result.exitCode != 0 {
        throw ExitCode(result.exitCode)
      }
    } catch let error as AppRunnerError {
      Logger.current.error(
        "SerenaStudio launch failed",
        error: error,
        metadata: ["serena.component": "studio"]
      )
      throw ExitCode(2)
    } catch let exitCode as ExitCode {
      throw exitCode
    } catch {
      Logger.current.error(
        "SerenaStudio failed",
        error: error,
        metadata: ["serena.component": "studio"]
      )
      throw ExitCode.failure
    }
  }

  private static func makeScenes(
    knobs: InspectorKnobStore,
    gitSnapshot: StudioGitSnapshot,
    loopbackStatus: StudioLoopbackStatus
  ) -> [AppSceneEntry<StudioView>] {
    let descriptors: [SceneDescriptor] = [
      SceneDescriptor(
        name: "default",
        description:
          "SerenaStudio multi-pane IDE workbench with file tree, diff review, and live telemetry"
      ),
      SceneDescriptor(
        name: "diff-review",
        description: "Split Swift diff review with CodeTokenizer highlighting and repository status"
      ),
      SceneDescriptor(
        name: "markdown-docs",
        description: "Streaming Markdown architecture runbook rendered with SerenaKit MarkdownView"
      ),
      SceneDescriptor(
        name: "modal-command",
        description:
          "Centered ModalDialog command palette overlay with keyboard actions and active toasts"
      ),
    ]
    return descriptors.map { descriptor in
      let sceneName = descriptor.name
      return AppSceneEntry(name: sceneName, description: descriptor.description) {
        let model = StudioModel.preset(
          for: sceneName,
          knobStore: knobs,
          gitSnapshot: gitSnapshot,
          loopbackStatus: loopbackStatus
        )
        return StudioView(model: model)
      }
    }
  }

  private static func shouldRunLiveBackends(
    args: CLIArgs,
    enableLiveServices: Bool
  ) -> Bool {
    if args.showHelp || args.listScenes {
      return false
    }
    if enableLiveServices {
      return true
    }
    return args.forceWindow
      || (args.shouldRunLiveWindow && SDL3DynamicLoader.probe().isAvailable)
  }

  private static func printSummary(
    _ result: AppRunResult,
    knobs: InspectorKnobStore,
    gitSnapshot: StudioGitSnapshot,
    loopbackStatus: StudioLoopbackStatus
  ) {
    if !result.standardOutput.isEmpty {
      print(result.standardOutput)
      return
    }
    let sceneLabel = result.sceneName ?? "default"
    let knobIDs = knobs.list().map(\.id).joined(separator: ", ")
    print("serena-studio completed (scene: \(sceneLabel), knobs: [\(knobIDs)])")
    let gitMode = gitSnapshot.isLive ? "live" : "fixture"
    print(
      "git: \(gitSnapshot.repoName)@\(gitSnapshot.branch) (\(gitMode), "
        + "\(gitSnapshot.changes.count) changes, \(gitSnapshot.recentCommits.count) commits)"
    )
    let probeMode = loopbackStatus.isLiveProbe ? "live" : "fixture"
    print(
      "loopback: \(loopbackStatus.endpoint) HTTP \(loopbackStatus.statusCode) "
        + "(\(loopbackStatus.formattedLatency), \(probeMode))"
    )
    if !result.writtenFiles.isEmpty {
      print("artifacts: \(result.writtenFiles.joined(separator: ", "))")
    }
    if result.traceFrameCount > 0 {
      let hitchStatus = result.traceHasHitch == true ? "hitch" : "clean"
      print("trace: \(result.traceFrameCount) frames (\(hitchStatus))")
    }
    if result.appliedHotTokens {
      print("hot-tokens: applied")
    }
  }
}
