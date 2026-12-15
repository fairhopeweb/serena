import ArgumentParser
import Logging
import SerenaComparison
import SerenaCore
import SerenaPerf

@main
struct SerenaBenchApp: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "serena-bench",
    abstract: "Run Serena performance benchmarks, GPU profiling, and allocation gates."
  )

  @OptionGroup
  var options: BenchCLIOptions

  mutating func run() async throws {
    SerenaLogging.bootstrapStandardError(defaultLevel: options.logLevel)
    if options.compare {
      try await options.workload.runComparison()
      return
    }
    let activeOptions = options
    let exitCode = await SerenaLogging.withComponent("bench") { _ in
      await Self.execute(options: activeOptions)
    }
    if !exitCode.isSuccess {
      throw exitCode
    }
  }

  private static func execute(options: BenchCLIOptions) async -> ExitCode {
    if options.gpuProfile {
      return await Self.runGPUProfileMode(options: options)
    }

    let allocationAudit = SerenaBenchmarks.steadyFrameAllocationAudit()
    let results = await SerenaBenchmarks.runAll(
      samples: options.effectiveSamples,
      warmup: options.workload.warmup,
      filter: options.workload.filter
    )

    if options.workload.json {
      print(BenchmarkRunner.formatJSON(results, allocationAudit: allocationAudit))
    } else {
      Self.printTextReport(results: results, allocationAudit: allocationAudit)
    }

    if options.checkAlloc && !allocationAudit.isZeroAllocation {
      Self.logAllocationGateFailure(allocationAudit)
      return .failure
    }
    return .success
  }

  private static func runGPUProfileMode(options: BenchCLIOptions) async -> ExitCode {
    let report = await SerenaBenchmarks.runGPUProfile(
      frames: options.effectiveGPUProfileFrames,
      warmup: options.workload.warmup,
      filter: options.workload.filter
    )
    if options.workload.json {
      print(BenchmarkRunner.formatGPUProfileJSON(report))
    } else {
      print("Serena GPU Backend Profile")
      print("")
      print(BenchmarkRunner.formatGPUProfileTable(report))
    }
    if options.checkAlloc {
      let allocationAudit = SerenaBenchmarks.steadyFrameAllocationAudit()
      if !allocationAudit.isZeroAllocation {
        Self.logAllocationGateFailure(allocationAudit)
        return .failure
      }
    }
    return .success
  }

  private static func logAllocationGateFailure(_ allocationAudit: AllocationDelta) {
    let gateError = BenchCLIError.allocationGateFailed(allocationAudit)
    Logger.current.error(
      "Steady-frame allocation gate failed",
      error: gateError,
      metadata: [
        "blocksDelta": "\(allocationAudit.blocksDelta)",
        "bytesDelta": "\(allocationAudit.bytesDelta)",
        "cumulativeAllocations": "\(allocationAudit.cumulativeAllocations)",
        "cumulativeAllocatedBytes": "\(allocationAudit.cumulativeAllocatedBytes)",
        "hasBlockCounter": "\(allocationAudit.hasBlockCounter)",
        "hasByteCounter": "\(allocationAudit.hasByteCounter)",
        "hasCumulativeCounter": "\(allocationAudit.hasCumulativeCounter)",
      ]
    )
  }

  private static func printTextReport(
    results: [BenchmarkResult],
    allocationAudit: AllocationDelta
  ) {
    print("Serena Benchmark Suite")
    print("")
    if results.isEmpty {
      print("(no benchmarks matched filter)")
    } else {
      print(BenchmarkRunner.formatTable(results))
    }
    print("")
    let allocStatus = allocationAudit.auditStatus
    print(
      "Steady-frame 120 Hz allocation audit (250 nodes, 120 ticks): \(allocStatus) "
        + "(\(allocationAudit.counterSummary))"
    )
    let liveRSS = AllocationGate.processRSSBytes()
    print("Live process RSS: \(BenchmarkRunner.formatMiB(liveRSS)) MiB (\(liveRSS) bytes)")
  }
}

extension AllocationDelta {
  package var auditStatus: String {
    guard hasAnyAllocatorCounter || hasCumulativeCounter else { return "UNAVAILABLE" }
    return isZeroAllocation ? "PASS" : "FAIL"
  }

  package var counterSummary: String {
    func measured(_ value: some BinaryInteger, _ available: Bool) -> String {
      available ? String(value) : "n/a"
    }
    return "blocksDelta=\(measured(blocksDelta, hasBlockCounter)), "
      + "bytesDelta=\(measured(bytesDelta, hasByteCounter)), "
      + "cumulativeAllocations=\(measured(cumulativeAllocations, hasCumulativeCounter)), "
      + "cumulativeAllocatedBytes=\(measured(cumulativeAllocatedBytes, hasCumulativeCounter))"
  }
}
