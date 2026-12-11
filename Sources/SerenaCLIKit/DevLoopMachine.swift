package import SerenaCore

/// Typed status values persisted to `.serena/dev-session.json` by `DevRunner`.
package enum DevSessionStatus: String, Sendable, Equatable {
  case building
  case rebuilding
  case running
  case buildFailed = "build_failed"
  case stopping
  case stopped
}

/// Typed build result values persisted to `.serena/dev-session.json` by `DevRunner`.
package enum DevBuildStatus: String, Sendable, Equatable {
  case building
  case succeeded
  case failed
}

/// Deterministic lifecycle state machine governing `serena dev`'s build, run, restart, and
/// shutdown transitions.
package enum DevLoopMachine: StateMachine {
  package enum BuildKind: Sendable, Equatable {
    case initial
    case rebuild
  }

  package enum State: Sendable, Equatable {
    case idle
    case building(Attempt, BuildKind)
    case running(Attempt)
    case stoppingChild(Attempt)
    case waitingForEdit(Attempt)
    case stopping(Attempt, Result<Int32, PackageError>)
    case stopped
  }

  package enum Event: Sendable, Equatable {
    case start
    case buildSucceeded(Attempt, binary: String)
    case buildFailed(Attempt, PackageError)
    case sourceChanged(Attempt)
    case childExited(Attempt, Int32)
    case childStopped(Attempt)
    case launchFailed(Attempt, PackageError)
    case shutdownRequested
    case teardownCompleted(Attempt)
  }

  package enum Effect: Sendable, Equatable {
    case build(Attempt, BuildKind)
    case launchChild(Attempt, binary: String)
    case stopChild(Attempt)
    case waitForNextEdit(Attempt)
    case teardown(Attempt)
    case finish(Result<Int32, PackageError>)
  }

  package static func step(
    state: inout State,
    sequence: inout AttemptSequence,
    event: Event
  ) -> Effects<Effect> {
    let result: Result<Int32, PackageError>
    switch (state, event) {
    case (.idle, .start):
      let build = sequence.next()
      state = .building(build, .initial)
      return .one(.build(build, .initial))
    case (.building(let active, _), .buildSucceeded(let build, let binary)) where active == build:
      let child = sequence.next()
      state = .running(child)
      return .one(.launchChild(child, binary: binary))
    case (.building(let active, .initial), .buildFailed(let id, let error)) where active == id:
      result = .failure(error)
    case (.building(let active, .rebuild), .buildFailed(let build, _)) where active == build:
      let watch = sequence.next()
      state = .waitingForEdit(watch)
      return .one(.waitForNextEdit(watch))
    case (.running(let active), .sourceChanged(let edited)) where active == edited:
      let stop = sequence.next()
      state = .stoppingChild(stop)
      return .one(.stopChild(stop))
    case (.stoppingChild(let active), .childStopped(let done)) where active == done,
      (.waitingForEdit(let active), .sourceChanged(let done)) where active == done:
      let build = sequence.next()
      state = .building(build, .rebuild)
      return .one(.build(build, .rebuild))
    case (.running(let active), .childExited(let child, let code)) where active == child:
      result = .success(code)
    case (.running(let active), .launchFailed(let child, let error)) where active == child:
      result = .failure(error)
    case (.stopping(let active, let outcome), .teardownCompleted(let done)) where active == done:
      state = .stopped
      return .one(.finish(outcome))
    case (.idle, .shutdownRequested), (.building, .shutdownRequested),
      (.running, .shutdownRequested), (.stoppingChild, .shutdownRequested),
      (.waitingForEdit, .shutdownRequested):
      result = .success(0)
    default:
      return .none
    }
    let teardown = sequence.next()
    state = .stopping(teardown, result)
    return .one(.teardown(teardown))
  }
}

extension DevRunner {
  internal static func resolveTokensPath(for options: DevOptions) -> String? {
    if let explicit = options.tokensPath {
      return explicit
    }
    let candidate = PackageFileSystem.joinPath(options.packagePath, "tokens.json")
    return PackageFileSystem.isRegularFile(at: candidate) ? "tokens.json" : nil
  }

  internal static func effectiveWatchRoots(
    options: DevOptions,
    resolvedTokensPath: String?
  ) -> [String] {
    var roots = options.watchPaths
    if let tokens = resolvedTokensPath, !roots.contains(tokens) {
      roots.append(tokens)
    }
    return roots
  }
}
