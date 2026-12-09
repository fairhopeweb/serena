internal import Darwin

let processStart = ContinuousClock.now

private func parseBenchID(_ args: [String]) -> String? {
  var idx = 1
  while idx < args.count {
    let arg = args[idx]
    if arg == "--bench", idx + 1 < args.count {
      return args[idx + 1]
    }
    if arg.hasPrefix("--bench=") {
      return String(arg.dropFirst("--bench=".count))
    }
    idx += 1
  }
  return nil
}

guard let benchID = parseBenchID(CommandLine.arguments) else {
  writeStderr("Usage: serena-fw-bench --bench <b1_1k|b1_5k|b2|b3_100k|b3_1m|b4|b5|b6>")
  exit(2)
}

do {
  let report: BenchReport
  switch benchID {
  case "b1_1k":
    report = await CommitWorkloads.runB1(
      benchID: "b1_1k",
      groupCount: 20,
      itemsPerGroup: 50,
      measuredCommits: 60
    )
  case "b1_5k":
    report = await CommitWorkloads.runB1(
      benchID: "b1_5k",
      groupCount: 50,
      itemsPerGroup: 100,
      measuredCommits: 30
    )
  case "b2":
    report = await CommitWorkloads.runB2()
  case "b3_100k":
    report = await CommitWorkloads.runB3(benchID: "b3_100k", rowCount: 100_000)
  case "b3_1m":
    report = await CommitWorkloads.runB3(benchID: "b3_1m", rowCount: 1_000_000)
  case "b4":
    report = try await GPUWorkloads.runB4()
  case "b5":
    report = try await GPUWorkloads.runB5()
  case "b6":
    report = try await GPUWorkloads.runB6(processStart: processStart)
  default:
    writeStderr("Unknown benchmark '\(benchID)'.")
    writeStderr("Expected one of: b1_1k, b1_5k, b2, b3_100k, b3_1m, b4, b5, b6")
    exit(2)
  }
  print(report.toSingleLineJSON())
  exit(0)
} catch {
  writeStderr("Benchmark '\(benchID)' failed: \(error)")
  exit(1)
}
