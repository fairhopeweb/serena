import ArgumentParser
import SerenaCore
import Testing

@testable import SerenaComparison
@testable import SerenaPerf

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

extension SerenaPerfTests {
  @Test("Comparison flags require explicit mode, both executable paths and a valid pair count")
  func arguments() throws {
    let commands = ["--base", "base", "--head", "head"]
    let mode = ["--compare"] + commands
    for invalid in [
      commands, ["--compare"], ["--compare", "--base", "base"],
      ["--compare", "--head", "head"], ["--pairs", "12"],
      mode + ["--check-alloc"], mode + ["--gpu-profile"],
      mode + ["--pairs", "5"], mode + ["--pairs", "128"],
    ] {
      #expect(throws: (any Error).self) { try BenchCLIOptions.parse(invalid) }
    }
    let parsed = try BenchCLIOptions.parse(mode + ["--pairs", "6", "--json"])
    #expect(parsed.compare)
    #expect(parsed.workload.json)
    #expect(parsed.workload.pairs == 6)
    #expect(parsed.workload.base == "base")
    #expect(parsed.workload.head == "head")
  }

  @Test("Both JSON formats are accepted and malformed or duplicate results are rejected")
  func formats() throws {
    func metrics(_ json: String) throws -> [String: Double] {
      try BenchRunOptions.metrics(from: Data(json.utf8), command: "probe")
    }
    let run = BenchmarkRunner.run(name: "layout", warmup: 0, samples: 1) {}
    let report = try metrics(BenchmarkRunner.formatJSON([run]))
    #expect(report["layout.p50Ms"] == BenchmarkRunner.roundJSONNumber(run.p50Ms, places: 3))
    #expect(try metrics(#"{"latency":1,"peak":42}"#) == ["latency": 1, "peak": 42])
    let duplicates = BenchmarkRunner.formatJSON([run, run])
    for invalid in [
      "{}", "null", "not json", duplicates, #"{"benchmarks":[]}"#,
      #"{"cost":"NaN"}"#, #"{"cost":1e999}"#,
      #"{"benchmarks":[{"name":"layout","p50Ms":-1}]}"#,
    ] {
      #expect(throws: (any Error).self) { try metrics(invalid) }
    }
  }

  #if os(macOS) || os(Linux)
    @Test("Child commands receive equivalent arguments and run once per pair in recorded order")
    func executableComparison() async throws {
      let root = "\(POSIXFileIO.temporaryDirectory)/serena probe \(UUID().uuidString)"
      try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false)
      defer { POSIXFileIO.removeIfExists(at: root) }
      for name in ["base", "head", "failed"] {
        let script = """
          #!/bin/sh
          [ "$#" -eq 7 ] || exit 2
          [ "$*" = "--json --samples 3 --warmup 0 --filter two words" ] || exit 3
          echo \(name) >> "${0%/*}/order"
          [ "\(name)" != failed ] || exit 4
          echo '{"duration":\(name == "base" ? 4 : 5)}'
          """
        let path = "\(root)/\(name)"
        try POSIXFileIO.writeUTF8(script, to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
      }
      func options(_ head: String) throws -> BenchRunOptions {
        try BenchRunOptions.parse([
          "--base", "\(root)/base", "--head", "\(root)/\(head)", "--pairs", "6",
          "--samples", "3", "--warmup", "0", "--filter", "two words",
        ])
      }
      let report = try await options("head").comparison()
      #expect(report.hasRegression)
      let expected = report.pairs.flatMap { pair in
        pair.first == .head ? ["head", "base"] : ["base", "head"]
      }
      let calls = try POSIXFileIO.readUTF8(at: "\(root)/order")
      #expect(calls.split(separator: "\n").map(String.init) == expected)
      await #expect(throws: (any Error).self) {
        try await options("failed").comparison()
      }
    }
  #endif
}
