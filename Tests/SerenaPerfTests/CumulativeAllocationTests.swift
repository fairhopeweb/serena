import SerenaBench
import SerenaPerf
import Testing

extension SerenaPerfTests {
  @Test("Text reports distinguish unmeasured counters from measured zeros")
  func unavailableCounters() {
    let delta = AllocationDelta(
      blocksDelta: 0, bytesDelta: 0, residentDelta: 0,
      hasBlockCounter: false, hasByteCounter: true
    )
    #expect(
      delta.counterSummary == "blocksDelta=n/a, bytesDelta=0, "
        + "cumulativeAllocations=n/a, cumulativeAllocatedBytes=n/a"
    )
  }

  @Test("AllocationDelta.isZeroAllocation enforces cumulative and net counters")
  func isZeroAllocationMatrix() {
    let transientCaught = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: 0,
      residentDelta: 0,
      hasBlockCounter: true,
      hasByteCounter: true,
      cumulativeAllocations: 1,
      cumulativeAllocatedBytes: 256,
      hasCumulativeCounter: true
    )
    #expect(transientCaught.isZeroNetAllocation)
    #expect(!transientCaught.isZeroAllocation)

    let bytesOnlyCaught = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: 0,
      residentDelta: 0,
      hasBlockCounter: true,
      hasByteCounter: true,
      cumulativeAllocations: 0,
      cumulativeAllocatedBytes: 64,
      hasCumulativeCounter: true
    )
    #expect(bytesOnlyCaught.isZeroNetAllocation)
    #expect(!bytesOnlyCaught.isZeroAllocation)

    let trulyZero = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: 0,
      residentDelta: 0,
      hasBlockCounter: true,
      hasByteCounter: true,
      cumulativeAllocations: 0,
      cumulativeAllocatedBytes: 0,
      hasCumulativeCounter: true
    )
    #expect(trulyZero.isZeroNetAllocation)
    #expect(trulyZero.isZeroAllocation)

    let noCumulativeFallback = AllocationDelta(
      blocksDelta: 0,
      bytesDelta: 0,
      residentDelta: 0,
      hasBlockCounter: false,
      hasByteCounter: true,
      cumulativeAllocations: 5,
      cumulativeAllocatedBytes: 1_024,
      hasCumulativeCounter: false
    )
    #expect(noCumulativeFallback.isZeroNetAllocation)
    #expect(noCumulativeFallback.isZeroAllocation)
  }

  @Test(
    "AllocationGate.measure detects transient allocate+free via cumulative counter",
    .enabled(if: AllocationGate.hasCumulativeAllocationCounter)
  )
  func cumulativeCounterCatchesTransientAllocation() {
    var sink: UInt64 = 0
    let delta = AllocationGate.measure(warmup: 2, iterations: 1) {
      let transient = [UInt8](repeating: 1, count: 256)
      sink &+= UInt64(transient[0]) &+ UInt64(transient[255])
      AllocationGate.blackBox(sink)
    }

    #expect(delta.hasCumulativeCounter)
    #expect(delta.blocksDelta == 0)
    #expect(delta.bytesDelta == 0)
    #expect(delta.isZeroNetAllocation)
    #expect(delta.cumulativeAllocations >= 1)
    #expect(delta.cumulativeAllocatedBytes >= 256)
    #expect(!delta.isZeroAllocation)
  }

  @Test(
    "Steady-frame 120 Hz audit achieves strict zero cumulative allocations",
    .enabled(if: AllocationGate.hasCumulativeAllocationCounter)
  )
  func steadyFrameStrictZeroCumulativeAllocations() {
    let delta = SerenaBenchmarks.steadyFrameAllocationAudit()
    #expect(delta.hasCumulativeCounter)
    #expect(delta.cumulativeAllocations == 0)
    #expect(delta.cumulativeAllocatedBytes == 0)
    #expect(delta.blocksDelta <= 0)
    #expect(delta.bytesDelta <= 0)
    #expect(delta.isZeroNetAllocation)
    #expect(delta.isZeroAllocation)
  }

  @Test(
    "Repeated back-to-back cumulative windows never double-count or hang",
    .enabled(if: AllocationGate.hasCumulativeAllocationCounter)
  )
  func repeatedCumulativeWindowsNeverDoubleCountOrHang() {
    var baselineCount: UInt64 = 0
    var baselineBytes: UInt64 = 0
    var sink: UInt64 = 0

    for round in 0..<10 {
      let zeroDelta = AllocationGate.measure(warmup: 1, iterations: 16) {
        sink &+= UInt64(round &+ 1)
        AllocationGate.blackBox(sink)
      }
      #expect(zeroDelta.hasCumulativeCounter)
      #expect(zeroDelta.cumulativeAllocations == 0)
      #expect(zeroDelta.cumulativeAllocatedBytes == 0)
      #expect(zeroDelta.isZeroAllocation)

      let allocDelta = AllocationGate.measure(warmup: 1, iterations: 1) {
        let transient = [UInt8](repeating: UInt8(round & 0xFF), count: 256)
        sink &+= UInt64(transient[0]) &+ UInt64(transient[255])
        AllocationGate.blackBox(sink)
      }
      #expect(allocDelta.hasCumulativeCounter)
      #expect(allocDelta.blocksDelta == 0)
      #expect(allocDelta.bytesDelta == 0)
      #expect(allocDelta.cumulativeAllocations >= 1)
      #expect(allocDelta.cumulativeAllocatedBytes >= 256)
      #expect(!allocDelta.isZeroAllocation)

      if round == 0 {
        baselineCount = allocDelta.cumulativeAllocations
        baselineBytes = allocDelta.cumulativeAllocatedBytes
      } else {
        #expect(allocDelta.cumulativeAllocations == baselineCount)
        #expect(allocDelta.cumulativeAllocatedBytes == baselineBytes)
      }
    }
  }
}
