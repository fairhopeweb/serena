private import Logging
private import SerenaCore

#if canImport(Dispatch)
  private import Dispatch
#endif

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif os(Windows)
  private import ucrt
#endif

internal struct ToolingLaunchOutcome: Sendable {
  let result: AppRunResult
  let summary: String?
}

@safe
internal enum ToolingProcessMain {
  /// Terminal CLI only. No native event loop has started or can start after this handoff.
  /// Yield the main queue permanently so async headless work can hop to MainActor.
  @available(*, noasync)
  static func runHeadless(
    executableName: String,
    operation: @escaping @Sendable () async throws -> ToolingLaunchOutcome
  ) -> Never {
    #if canImport(Dispatch)
      Task.detached(priority: .userInitiated) {
        do {
          let outcome = try await operation()
          printOutcome(outcome)
          exitProcess(outcome.result.exitCode)
        } catch {
          fail(error, executableName: executableName)
        }
      }
      dispatchMain()
    #else
      let detail = "Headless process launch requires Dispatch; use SerenaAppRunner.run instead."
      fail(AppRunnerError.invalidCLIArgs(.invalidArgument(detail)), executableName: executableName)
    #endif
  }

  static func printOutcome(_ outcome: ToolingLaunchOutcome) {
    if !outcome.result.standardOutput.isEmpty {
      print(outcome.result.standardOutput)
    } else if let summary = outcome.summary, !summary.isEmpty {
      print(summary)
    }
  }

  static func fail(_ error: any Error, executableName: String) -> Never {
    SerenaLogging.bootstrapStandardError()
    let isCLIError = error is AppRunnerError
    let detail = isCLIError ? "CLI error" : "failed"
    Logger.current.error(
      "\(executableName) \(detail)",
      error: error,
      metadata: ["serena.component": "runner"]
    )
    exitProcess(isCLIError ? 64 : 1)
  }

  static func exitProcess(_ code: Int32) -> Never {
    #if canImport(Darwin)
      Darwin.exit(code)
    #elseif canImport(Glibc)
      Glibc.exit(code)
    #elseif canImport(Musl)
      Musl.exit(code)
    #elseif os(Windows)
      ucrt.exit(code)
    #else
      fatalError("Process exit with code \(code)")
    #endif
  }
}
