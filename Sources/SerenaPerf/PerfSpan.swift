private import CSerenaAlloc
private import SerenaCore

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

/// Synchronous intervals for Instruments and portable JSON Lines traces.
@safe
public enum PerfSpan {
  /// Measures `body` on the calling thread, closing the interval even if it throws.
  ///
  /// Pass a constant `false` to compile out instrumentation, including construction of `name`.
  /// With no JSON sink, only an active Apple signpost listener requests a name. Names appear
  /// publicly in Instruments, so keep user data out of them. A sink receives one complete
  /// newline-terminated JSON object per interval, synchronously on the calling thread.
  @inlinable
  public static func measure<Result: ~Copyable>(
    _ name: @autoclosure () -> String,
    enabled: Bool = true,
    jsonl: ((String) -> Void)? = nil,
    _ body: () throws -> Result
  ) rethrows -> Result {
    guard enabled else { return try body() }
    #if !canImport(Darwin)
      guard jsonl != nil else { return try body() }
    #endif
    return try measureEnabled(name, jsonl: jsonl, body)
  }

  @usableFromInline
  internal static func measureEnabled<Result: ~Copyable>(
    _ name: () -> String,
    jsonl: ((String) -> Void)?,
    _ body: () throws -> Result
  ) rethrows -> Result {
    let signposts = serena_signposts_enabled()
    guard signposts || jsonl != nil else { return try body() }
    let label = name()
    let identifier = signposts ? label.withCString { unsafe serena_signpost_begin($0) } : 0
    let start = jsonl == nil ? nil : Start()
    defer {
      if identifier != 0 { serena_signpost_end(identifier) }
      if let start, let jsonl { start.finish(name: label, emit: jsonl) }
    }
    return try body()
  }

  private struct Start {
    let timestamp = Date.now.timeIntervalSince1970
    let cpu = ProcessMetrics.threadCPUTime()
    let instant = ContinuousClock.now

    func finish(name: String, emit: (String) -> Void) {
      let elapsed = instant.duration(to: .now)
      let end = ProcessMetrics.threadCPUTime()
      let record = Record(
        name: name,
        startUnixSeconds: timestamp,
        durationMs: BenchmarkRunner.durationToMilliseconds(elapsed),
        threadUserSeconds: max(0, end.userSeconds - cpu.userSeconds),
        threadSystemSeconds: max(0, end.systemSeconds - cpu.systemSeconds),
        residentBytes: ProcessMetrics.residentBytes()
      )
      if let data = try? JSONEncoder().encode(record) {
        emit(String(decoding: data, as: UTF8.self) + "\n")
      }
    }
  }

  private struct Record: Encodable {
    let name: String
    let startUnixSeconds: Double
    let durationMs: Double
    let threadUserSeconds: Double
    let threadSystemSeconds: Double
    let residentBytes: UInt64
  }
}
