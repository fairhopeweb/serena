import Darwin
import Foundation

// Record process start time as the very first statement of main() for cold-start B6.
let processStartTime = ContinuousClock.now

private func parseBenchArgument() -> String? {
  let args = CommandLine.arguments
  var index = 1
  while index < args.count {
    let arg = args[index]
    if arg == "--bench", index + 1 < args.count {
      return args[index + 1]
    }
    if arg.hasPrefix("--bench=") {
      return String(arg.dropFirst("--bench=".count))
    }
    index += 1
  }
  return nil
}

private func printUsageAndExit() -> Never {
  let msg = "Usage: swiftui-fw-bench --bench <b1_1k|b1_5k|b2|b3_100k|b3_1m|b4|b5|b6>\n"
  fputs(msg, stderr)
  exit(2)
}

guard let benchID = parseBenchArgument() else {
  printUsageAndExit()
}

let result: BenchResult
switch benchID {
case "b1_1k":
  result = runBenchB1(
    benchID: "b1_1k",
    groupCount: 20,
    rowsPerGroup: 50,
    warmupFrames: 10,
    measuredFrames: 60
  )
case "b1_5k":
  result = runBenchB1(
    benchID: "b1_5k",
    groupCount: 50,
    rowsPerGroup: 100,
    warmupFrames: 10,
    measuredFrames: 30
  )
case "b2":
  result = runBenchB2()
case "b3_100k":
  result = runBenchB3(benchID: "b3_100k", rowCount: 100_000)
case "b3_1m":
  result = runBenchB3(benchID: "b3_1m", rowCount: 1_000_000)
case "b4":
  result = runBenchB4()
case "b5":
  result = runBenchB5()
case "b6":
  result = runBenchB6(processStartTime: processStartTime)
default:
  fputs("Unknown bench: \(benchID)\n", stderr)
  printUsageAndExit()
}

print(result.toSingleLineJSON())
fflush(stdout)
exit(0)
