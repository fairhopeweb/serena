import SerenaPerf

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
private enum BenchProcessIO {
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
      preconditionFailure("serena-bench exited with code \(code)")
    #endif
  }
}

@main
struct SerenaBenchApp {
  static func main() async {
    let options: BenchCLIOptions
    do {
      options = try BenchCLIOptions.parse(CommandLine.arguments)
    } catch {
      BenchProcessIO.writeStderr(error.description)
      BenchProcessIO.terminate(code: error.exitCode)
    }

    if options.showHelp {
      print(BenchCLIOptions.usageText)
      return
    }

    if options.gpuProfile {
      await Self.runGPUProfileMode(options: options)
      return
    }

    let allocationAudit = SerenaBenchmarks.steadyFrameAllocationAudit()
    let results = await SerenaBenchmarks.runAll(
      samples: options.samples,
      filter: options.filter
    )

    if options.json {
      print(BenchmarkRunner.formatJSON(results, allocationAudit: allocationAudit))
    } else {
      printTextReport(results: results, allocationAudit: allocationAudit)
    }

    if options.checkAlloc && !allocationAudit.isZeroNetAllocation {
      let gateError = BenchCLIError.allocationGateFailed(allocationAudit)
      BenchProcessIO.writeStderr(gateError.description)
      BenchProcessIO.terminate(code: gateError.exitCode)
    }
  }

  private static func runGPUProfileMode(options: BenchCLIOptions) async {
    let report = await SerenaBenchmarks.runGPUProfile(
      frames: options.effectiveGPUProfileFrames,
      filter: options.filter
    )
    if options.json {
      print(BenchmarkRunner.formatGPUProfileJSON(report))
    } else {
      print("Serena GPU Backend Profile")
      print("")
      print(BenchmarkRunner.formatGPUProfileTable(report))
    }
    if options.checkAlloc {
      let allocationAudit = SerenaBenchmarks.steadyFrameAllocationAudit()
      if !allocationAudit.isZeroNetAllocation {
        let gateError = BenchCLIError.allocationGateFailed(allocationAudit)
        BenchProcessIO.writeStderr(gateError.description)
        BenchProcessIO.terminate(code: gateError.exitCode)
      }
    }
  }

  private static func printTextReport(
    results: [BenchmarkResult],
    allocationAudit: AllocationDelta
  ) {
    print("Serena Phase 7 Release Benchmark Suite")
    print("")
    if results.isEmpty {
      print("(no benchmarks matched filter)")
    } else {
      print(BenchmarkRunner.formatTable(results))
    }
    print("")
    let allocStatus = allocationAudit.isZeroNetAllocation ? "PASS" : "FAIL"
    print(
      "Steady-frame 120 Hz allocation audit (250 nodes, 120 ticks): "
        + "\(allocStatus) "
        + "(blocksDelta=\(allocationAudit.blocksDelta), "
        + "bytesDelta=\(allocationAudit.bytesDelta), "
        + "hasBlockCounter=\(allocationAudit.hasBlockCounter), "
        + "hasByteCounter=\(allocationAudit.hasByteCounter))"
    )
    let liveRSS = AllocationGate.processRSSBytes()
    print("Live process RSS: \(BenchmarkRunner.formatMiB(liveRSS)) MiB (\(liveRSS) bytes)")
  }
}
