import Serena
import SerenaInspector
import SerenaMacros
import SerenaTooling

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(ucrt)
  private import ucrt
#endif

@safe
private enum StudioProcessIO {
  static func writeStderr(_ line: String) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let bytes = Array((line + "\n").utf8)
      bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < bytes.count {
          let written = unsafe write(STDERR_FILENO, base + offset, bytes.count - offset)
          if written > 0 {
            offset += written
          } else if written < 0 && errno == EINTR {
            continue
          } else {
            break
          }
        }
      }
    #else
      print(line)
    #endif
  }

  static func terminate(code: Int32) -> Never {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      exit(code)
    #elseif canImport(ucrt)
      exit(code)
    #else
      preconditionFailure("serena-studio exited with code \(code)")
    #endif
  }
}

/// Studio CLI switches extracted before forwarding standard flags to `SerenaAppRunner`.
private struct StudioLaunchOptions: Sendable {
  let enableLiveServices: Bool
  let repoPath: String
  let runnerArguments: [String]
}

@main
struct SerenaStudioApp {
  private static let cliValueFlags: Set<String> = [
    "--snap", "--tree", "--script", "--trace", "--strip", "--video",
    "--at", "--size", "--scale", "--theme", "--fps", "--frames",
    "--cols", "--title", "--present-mode", "--scene", "--inspector-sock",
    "--hot-tokens",
  ]

  static func main() {
    let options: StudioLaunchOptions
    do {
      options = try Self.parseLaunchOptions(CommandLine.arguments)
    } catch {
      StudioProcessIO.writeStderr("serena-studio: \(error.description)")
      StudioProcessIO.terminate(code: 2)
    }

    let knobs = StudioKnobs.makeStore()
    let shouldProbeLive = Self.shouldRunLiveBackends(options: options)

    let (gitSnapshot, loopbackStatus): (StudioGitSnapshot, StudioLoopbackStatus)
    if shouldProbeLive {
      let repoPath = options.repoPath
      (gitSnapshot, loopbackStatus) = MainThreadAwaiter.wait {
        let git = await StudioGitService.loadSnapshot(repoPath: repoPath)
        let probe = await StudioLoopbackService.runSelfProbe(snapshot: git)
        return (git, probe)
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
        scenes: scenes,
        arguments: options.runnerArguments,
        executableName: "serena-studio",
        knobs: knobs
      )
      Self.printSummary(
        result,
        knobs: knobs,
        gitSnapshot: gitSnapshot,
        loopbackStatus: loopbackStatus
      )
    } catch let error as AppRunnerError {
      StudioProcessIO.writeStderr("serena-studio: \(error.description)")
      StudioProcessIO.terminate(code: 2)
    } catch {
      StudioProcessIO.writeStderr("serena-studio: \(error)")
      StudioProcessIO.terminate(code: 1)
    }
  }

  private static func makeScenes(
    knobs: InspectorKnobStore,
    gitSnapshot: StudioGitSnapshot,
    loopbackStatus: StudioLoopbackStatus
  ) -> [AppSceneEntry<StudioView>] {
    let descriptors: [SceneDescriptor] = [
      DefaultStudioScene.serenaSceneDescriptor,
      DiffReviewStudioScene.serenaSceneDescriptor,
      MarkdownDocsStudioScene.serenaSceneDescriptor,
      ModalCommandStudioScene.serenaSceneDescriptor,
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

  private static func parseLaunchOptions(
    _ arguments: [String]
  ) throws(CLIArgsError) -> StudioLaunchOptions {
    var enableLive = false
    var repoPath = "."
    var forwarded: [String] = []
    forwarded.reserveCapacity(arguments.count)

    if let first = arguments.first {
      forwarded.append(first)
    }

    var index = 1
    while index < arguments.count {
      let arg = arguments[index]
      index += 1

      if Self.cliValueFlags.contains(arg) {
        forwarded.append(arg)
        if index < arguments.count {
          forwarded.append(arguments[index])
          index += 1
        }
        continue
      }
      if arg == "--live-git" {
        enableLive = true
        continue
      }
      if arg.hasPrefix("--live-git=") {
        throw .unknownFlag(arg)
      }
      if arg == "--repo" {
        repoPath = try Self.consumeRepoValue(arguments: arguments, index: &index)
        enableLive = true
        continue
      }
      if arg.hasPrefix("--repo=") {
        let value = String(arg.dropFirst("--repo=".count))
        guard !value.isEmpty else {
          throw .emptyValue(flag: "--repo")
        }
        repoPath = value
        enableLive = true
        continue
      }
      forwarded.append(arg)
    }

    return StudioLaunchOptions(
      enableLiveServices: enableLive,
      repoPath: repoPath,
      runnerArguments: forwarded
    )
  }

  private static func consumeRepoValue(
    arguments: [String],
    index: inout Int
  ) throws(CLIArgsError) -> String {
    guard index < arguments.count else {
      throw .missingValue(flag: "--repo")
    }
    let value = arguments[index]
    index += 1
    if value.isEmpty {
      throw .emptyValue(flag: "--repo")
    }
    if value.hasPrefix("-") {
      throw .missingValue(flag: "--repo")
    }
    return value
  }

  private static func shouldRunLiveBackends(options: StudioLaunchOptions) -> Bool {
    guard let parsed = try? CLIArgs.parse(options.runnerArguments, dropExecutableName: true) else {
      return false
    }
    if parsed.showHelp || parsed.listScenes {
      return false
    }
    if options.enableLiveServices {
      return true
    }
    return parsed.forceWindow
      || (parsed.shouldRunLiveWindow && SDL3DynamicLoader.probe().isAvailable)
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
