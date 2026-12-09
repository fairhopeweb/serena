internal import Darwin
internal import Serena

/// Process memory helpers querying Darwin `phys_footprint` (`task_vm_info`) and `ru_maxrss`.
@safe
internal enum MemoryMetrics {
  static func physFootprintMiB() -> Double {
    Double(physFootprintBytes()) / (1024.0 * 1024.0)
  }

  static func physFootprintBytes() -> UInt64 {
    var vmInfo = task_vm_info_data_t()
    var vmCount = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
    )
    let kr: kern_return_t = withUnsafeMutablePointer(to: &vmInfo) { ptr in
      unsafe ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { intPtr in
        unsafe task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &vmCount)
      }
    }
    if kr == KERN_SUCCESS && vmInfo.phys_footprint > 0 {
      return UInt64(vmInfo.phys_footprint)
    }

    var basic = mach_task_basic_info_data_t()
    var basicCount = mach_msg_type_number_t(
      MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<integer_t>.size
    )
    let kr2: kern_return_t = withUnsafeMutablePointer(to: &basic) { ptr in
      unsafe ptr.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) { intPtr in
        unsafe task_info(
          mach_task_self_,
          task_flavor_t(MACH_TASK_BASIC_INFO),
          intPtr,
          &basicCount
        )
      }
    }
    if kr2 == KERN_SUCCESS {
      return UInt64(basic.resident_size)
    }
    return 0
  }

  static func maxRSSMiB() -> Double {
    var usage = rusage()
    guard unsafe getrusage(RUSAGE_SELF, &usage) == 0, usage.ru_maxrss > 0 else {
      return 0.0
    }
    return Double(usage.ru_maxrss) / (1024.0 * 1024.0)
  }
}

/// Summary statistics computed over latency or frame-interval samples in milliseconds.
internal struct LatencyStats: Sendable {
  let p50Ms: Double
  let p95Ms: Double
  let p99Ms: Double
  let meanMs: Double
  let minMs: Double
  let maxMs: Double

  static func compute(from samples: [Double]) -> LatencyStats {
    guard !samples.isEmpty else {
      return LatencyStats(p50Ms: 0, p95Ms: 0, p99Ms: 0, meanMs: 0, minMs: 0, maxMs: 0)
    }
    let sorted = samples.sorted()
    let sum = sorted.reduce(0.0, +)
    return LatencyStats(
      p50Ms: percentile(sorted, fraction: 0.50),
      p95Ms: percentile(sorted, fraction: 0.95),
      p99Ms: percentile(sorted, fraction: 0.99),
      meanMs: sum / Double(sorted.count),
      minMs: sorted.first ?? 0.0,
      maxMs: sorted.last ?? 0.0
    )
  }

  private static func percentile(_ sorted: [Double], fraction: Double) -> Double {
    guard !sorted.isEmpty else { return 0.0 }
    guard sorted.count > 1 else { return sorted[0] }
    let clamped = min(max(fraction, 0.0), 1.0)
    let pos = clamped * Double(sorted.count - 1)
    let lo = min(max(Int(pos.rounded(.down)), 0), sorted.count - 1)
    let hi = min(lo + 1, sorted.count - 1)
    let weight = pos - Double(lo)
    if lo == hi || weight == 0.0 {
      return sorted[lo]
    }
    return sorted[lo] + (sorted[hi] - sorted[lo]) * weight
  }
}

/// Exact single-line JSON benchmark output contract for Doc 13.
internal struct BenchReport: Sendable {
  let framework: String = "serena"
  let bench: String
  let p50Ms: Double
  let p95Ms: Double
  let p99Ms: Double
  let meanMs: Double
  let minMs: Double
  let maxMs: Double
  let fps: Double
  let droppedFrames: Int
  let totalFrames: Int
  let realizedNodes: Int
  let rssMiB: Double
  let notes: String

  static func fromStats(
    bench: String,
    stats: LatencyStats,
    fps: Double? = nil,
    droppedFrames: Int = 0,
    totalFrames: Int,
    realizedNodes: Int,
    rssMiB: Double,
    notes: String
  ) -> BenchReport {
    let resolvedFPS = fps ?? (stats.meanMs > 0 ? 1_000.0 / stats.meanMs : 0.0)
    return BenchReport(
      bench: bench,
      p50Ms: stats.p50Ms,
      p95Ms: stats.p95Ms,
      p99Ms: stats.p99Ms,
      meanMs: stats.meanMs,
      minMs: stats.minMs,
      maxMs: stats.maxMs,
      fps: resolvedFPS,
      droppedFrames: droppedFrames,
      totalFrames: totalFrames,
      realizedNodes: realizedNodes,
      rssMiB: rssMiB,
      notes: notes
    )
  }

  func toSingleLineJSON() -> String {
    var out = "{"
    out.append("\"framework\":\"\(escapeJSON(framework))\",")
    out.append("\"bench\":\"\(escapeJSON(bench))\",")
    out.append("\"p50_ms\":\(formatFixed(p50Ms, decimals: 6)),")
    out.append("\"p95_ms\":\(formatFixed(p95Ms, decimals: 6)),")
    out.append("\"p99_ms\":\(formatFixed(p99Ms, decimals: 6)),")
    out.append("\"mean_ms\":\(formatFixed(meanMs, decimals: 6)),")
    out.append("\"min_ms\":\(formatFixed(minMs, decimals: 6)),")
    out.append("\"max_ms\":\(formatFixed(maxMs, decimals: 6)),")
    out.append("\"fps\":\(formatFixed(fps, decimals: 2)),")
    out.append("\"dropped_frames\":\(droppedFrames),")
    out.append("\"total_frames\":\(totalFrames),")
    out.append("\"realized_nodes\":\(realizedNodes),")
    out.append("\"rss_mib\":\(formatFixed(rssMiB, decimals: 3)),")
    out.append("\"notes\":\"\(escapeJSON(notes))\"")
    out.append("}")
    return out
  }
}

internal func durationMs(_ duration: Duration) -> Double {
  let (seconds, attoseconds) = duration.components
  return max(0.0, Double(seconds) * 1_000.0 + Double(attoseconds) / 1_000_000_000_000_000.0)
}

internal func durationSeconds(_ duration: Duration) -> Double {
  let (seconds, attoseconds) = duration.components
  return max(0.0, Double(seconds) + Double(attoseconds) / 1_000_000_000_000_000_000.0)
}

internal func formatFixed(_ value: Double, decimals: Int) -> String {
  let safe = value.isFinite ? value : 0.0
  let negative = safe < 0.0
  let absVal = abs(safe)
  var scale = 1.0
  for _ in 0..<decimals {
    scale *= 10.0
  }
  let scaled = UInt64((absVal * scale).rounded())
  let divisor = UInt64(scale)
  let intPart = scaled / divisor
  let fracPart = scaled % divisor
  var fracStr = String(fracPart)
  if fracStr.count < decimals {
    fracStr = String(repeating: "0", count: decimals - fracStr.count) + fracStr
  }
  let prefix = negative && scaled > 0 ? "-" : ""
  return decimals > 0 ? "\(prefix)\(intPart).\(fracStr)" : "\(prefix)\(intPart)"
}

private func escapeJSON(_ raw: String) -> String {
  var result = ""
  result.reserveCapacity(raw.count)
  for scalar in raw.unicodeScalars {
    switch scalar {
    case "\"":
      result.append("\\\"")
    case "\\":
      result.append("\\\\")
    case "\n":
      result.append("\\n")
    case "\r":
      result.append("\\r")
    case "\t":
      result.append("\\t")
    default:
      if scalar.value < 0x20 {
        let hex = String(scalar.value, radix: 16, uppercase: false)
        result.append("\\u\(String(repeating: "0", count: max(0, 4 - hex.count)))\(hex)")
      } else {
        result.unicodeScalars.append(scalar)
      }
    }
  }
  return result
}

/// Asserts that `session` is running on Serena's real native Apple Metal GPU backend.
@AppActor
internal func assertMetalGPU(session: AppSession) async {
  let isHardware = await session.isUsingHardwareGPU
  let info = await session.pipeline.adapterInfo
  precondition(
    isHardware && info.backendKind == .metalNative,
    "SerenaMetal hardware GPU required, got backendKind=\(info.backendKind) name=\(info.name)"
  )
}

/// Writes an error message to stderr without touching stdout.
@safe
internal func writeStderr(_ message: String) {
  let line = message + "\n"
  line.withCString { ptr in
    _ = unsafe fputs(ptr, stderr)
  }
}

/// Prevents the optimizer from eliminating benchmark checksums.
@inline(never)
internal func consumeChecksum(_ value: UInt64) {
  if value == 0xDEAD_BEEF_CAFE_BABE && CommandLine.arguments.count == 999_999 {
    writeStderr("sink:\(value)")
  }
}
