import Darwin
import Foundation

struct BenchResult {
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

  func toSingleLineJSON() -> String {
    let fields: [String] = [
      "\"framework\":\"swiftui\"",
      "\"bench\":\"\(jsonEscape(bench))\"",
      "\"p50_ms\":\(formatDouble(p50Ms))",
      "\"p95_ms\":\(formatDouble(p95Ms))",
      "\"p99_ms\":\(formatDouble(p99Ms))",
      "\"mean_ms\":\(formatDouble(meanMs))",
      "\"min_ms\":\(formatDouble(minMs))",
      "\"max_ms\":\(formatDouble(maxMs))",
      "\"fps\":\(formatDouble(fps))",
      "\"dropped_frames\":\(droppedFrames)",
      "\"total_frames\":\(totalFrames)",
      "\"realized_nodes\":\(realizedNodes)",
      "\"rss_mib\":\(formatDouble(rssMiB))",
      "\"notes\":\"\(jsonEscape(notes))\"",
    ]
    return "{\(fields.joined(separator: ","))}"
  }
}

struct SampleStats {
  let p50Ms: Double
  let p95Ms: Double
  let p99Ms: Double
  let meanMs: Double
  let minMs: Double
  let maxMs: Double

  init(samplesMs: [Double]) {
    guard !samplesMs.isEmpty else {
      self.p50Ms = 0.0
      self.p95Ms = 0.0
      self.p99Ms = 0.0
      self.meanMs = 0.0
      self.minMs = 0.0
      self.maxMs = 0.0
      return
    }
    let sorted = samplesMs.sorted()
    self.minMs = sorted[0]
    self.maxMs = sorted[sorted.count - 1]
    self.meanMs = samplesMs.reduce(0.0, +) / Double(samplesMs.count)
    self.p50Ms = Self.percentile(sorted, 50.0)
    self.p95Ms = Self.percentile(sorted, 95.0)
    self.p99Ms = Self.percentile(sorted, 99.0)
  }

  private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
    guard sorted.count > 1 else {
      return sorted.first ?? 0.0
    }
    let rank = (p / 100.0) * Double(sorted.count - 1)
    let lo = Int(rank.rounded(.down))
    let hi = min(lo + 1, sorted.count - 1)
    let frac = rank - Double(lo)
    return sorted[lo] + frac * (sorted[hi] - sorted[lo])
  }
}

func durationMs(_ duration: Duration) -> Double {
  let comps = duration.components
  return Double(comps.seconds) * 1_000.0 + Double(comps.attoseconds) / 1_000_000_000_000_000.0
}

func currentPhysFootprintMiB() -> Double {
  var info = task_vm_info_data_t()
  var count = mach_msg_type_number_t(
    MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride
  )
  let kr = withUnsafeMutablePointer(to: &info) { ptr in
    ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
      task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
    }
  }
  guard kr == KERN_SUCCESS else {
    return 0.0
  }
  return Double(info.phys_footprint) / (1024.0 * 1024.0)
}

func currentRuMaxRSSMiB() -> Double {
  var usage = rusage()
  guard getrusage(RUSAGE_SELF, &usage) == 0 else {
    return 0.0
  }
  return Double(usage.ru_maxrss) / (1024.0 * 1024.0)
}

func formatDouble(_ value: Double) -> String {
  guard value.isFinite else {
    return "0.0"
  }
  return String(format: "%.4f", value)
}

func jsonEscape(_ raw: String) -> String {
  var out = ""
  out.reserveCapacity(raw.count)
  for ch in raw {
    switch ch {
    case "\"":
      out.append("\\\"")
    case "\\":
      out.append("\\\\")
    case "\n":
      out.append("\\n")
    case "\r":
      out.append("\\r")
    case "\t":
      out.append("\\t")
    default:
      out.append(ch)
    }
  }
  return out
}

struct DeterministicRNG {
  private var state: UInt64

  init(seed: UInt64) {
    self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
  }

  mutating func nextUInt64() -> UInt64 {
    var x = state
    x ^= x >> 12
    x ^= x << 25
    x ^= x >> 27
    state = x
    return x &* 0x2545_F491_4F6C_DD1D
  }

  mutating func nextInt(upperBound: Int) -> Int {
    guard upperBound > 1 else {
      return 0
    }
    return Int(nextUInt64() % UInt64(upperBound))
  }
}

/// Deterministic CPU busy-work burning real wall-clock cycles via FNV-1a hashing.
@inline(never)
func burnFNV1aBusyWork(milliseconds targetMs: Double, seed: UInt64) -> UInt64 {
  let clock = ContinuousClock()
  let start = clock.now
  var hash: UInt64 = 0xCBF2_9CE4_8422_2325 ^ seed
  var counter: UInt64 = seed &+ 1
  while durationMs(clock.now - start) < targetMs {
    for _ in 0..<1024 {
      hash ^= counter & 0xFF
      hash = hash &* 0x0000_0100_0000_01B3
      hash ^= (counter >> 8) & 0xFF
      hash = hash &* 0x0000_0100_0000_01B3
      counter &+= 1
    }
  }
  return hash
}

@MainActor
final class EvalTracker {
  var initialMounts: Int = 0
  var measuredBodyEvals: Int = 0
  var measuring: Bool = false
  var activeNodes: Set<Int> = []
  var peakActiveNodes: Int = 0

  func recordBodyEval(id: Int) {
    if measuring {
      measuredBodyEvals += 1
    } else {
      initialMounts += 1
    }
    _ = id
  }

  func recordAppear(id: Int) {
    activeNodes.insert(id)
    if activeNodes.count > peakActiveNodes {
      peakActiveNodes = activeNodes.count
    }
  }

  func recordDisappear(id: Int) {
    activeNodes.remove(id)
  }
}
