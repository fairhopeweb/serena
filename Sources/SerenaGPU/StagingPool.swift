package import SerenaRender

/// Small `@safe` leaf owning raw aligned host-mapped memory for a single staging chunk.
///
/// Isolates all unsafe buffer allocation and `memcpy` operations away from `StagingPool`, ensuring
/// zero CoW and zero ARC traffic across steady frames.
@safe
@usableFromInline
internal struct MappedStagingBuffer: ~Copyable {
  let capacity: Int
  private var storage: UnsafeMutableRawBufferPointer

  init(capacity: Int, alignment: Int = 256) {
    precondition(capacity > 0, "MappedStagingBuffer capacity must be positive")
    self.capacity = capacity
    unsafe self.storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: capacity,
      alignment: alignment
    )
    if let base = unsafe storage.baseAddress {
      unsafe base.initializeMemory(as: UInt8.self, repeating: 0, count: capacity)
    }
  }

  mutating func write(at offset: Int, from source: RawSpan) {
    let count = source.byteCount
    guard count > 0 else { return }
    precondition(offset >= 0 && offset + count <= capacity, "Staging write out of chunk bounds")
    source.withUnsafeBytes { rawSource in
      guard let dstBase = unsafe storage.baseAddress,
        let srcBase = rawSource.baseAddress
      else {
        return
      }
      unsafe (dstBase + offset).copyMemory(from: srcBase, byteCount: count)
    }
  }

  mutating func writeRowSlice(
    at offset: Int,
    from source: RawSpan,
    sourceOffset: Int,
    byteCount: Int
  ) {
    guard byteCount > 0 else { return }
    precondition(
      offset >= 0 && offset + byteCount <= capacity
        && sourceOffset >= 0 && sourceOffset + byteCount <= source.byteCount,
      "Staging row copy out of bounds"
    )
    source.withUnsafeBytes { rawSource in
      guard let dstBase = unsafe storage.baseAddress,
        let srcBase = rawSource.baseAddress
      else {
        return
      }
      unsafe (dstBase + offset).copyMemory(from: srcBase + sourceOffset, byteCount: byteCount)
    }
  }

  mutating func zeroFill(at offset: Int, count: Int) {
    guard count > 0 else { return }
    precondition(offset >= 0 && offset + count <= capacity, "Staging zero-fill out of chunk bounds")
    if let base = unsafe storage.baseAddress {
      unsafe (base + offset).initializeMemory(as: UInt8.self, repeating: 0, count: count)
    }
  }

  func readBytes(at offset: Int, count: Int) -> [UInt8] {
    guard count > 0 else { return [] }
    precondition(offset >= 0 && offset + count <= capacity, "Staging read out of bounds")
    var out = [UInt8](repeating: 0, count: count)
    out.withUnsafeMutableBytes { dst in
      guard let dstBase = dst.baseAddress,
        let srcBase = unsafe storage.baseAddress
      else {
        return
      }
      unsafe dstBase.copyMemory(from: srcBase + offset, byteCount: count)
    }
    return out
  }

  deinit {
    unsafe storage.deallocate()
  }
}

/// Destination resource for a staged GPU upload recorded by `StagingPool`.
package enum StagingDestination: Sendable, Equatable {
  case buffer(id: UInt64, offset: Int)
  case textureRect(id: UInt64, x: Int, y: Int, width: Int, height: Int, bytesPerRow: Int)
}

/// Single copy command recorded out of a mapped staging chunk during `StagingPool.flush`.
package struct StagedCopy: Sendable, Equatable {
  package let chunkID: UInt64
  package let sourceOffset: Int
  package let byteCount: Int
  package let destination: StagingDestination

  package init(
    chunkID: UInt64,
    sourceOffset: Int,
    byteCount: Int,
    destination: StagingDestination
  ) {
    self.chunkID = chunkID
    self.sourceOffset = sourceOffset
    self.byteCount = byteCount
    self.destination = destination
  }
}

/// Diagnostic counters tracking `StagingPool` allocations, recycling, and direct fast-path writes.
package struct StagingStats: BitwiseCopyable, Sendable, Equatable {
  package var chunkAllocations: UInt64
  package var recycledChunks: UInt64
  package var writes: UInt64
  package var bytesStaged: UInt64
  package var directWrites: UInt64
  package var flushes: UInt64
  package var retiredFences: UInt64

  package init(
    chunkAllocations: UInt64 = 0,
    recycledChunks: UInt64 = 0,
    writes: UInt64 = 0,
    bytesStaged: UInt64 = 0,
    directWrites: UInt64 = 0,
    flushes: UInt64 = 0,
    retiredFences: UInt64 = 0
  ) {
    self.chunkAllocations = chunkAllocations
    self.recycledChunks = recycledChunks
    self.writes = writes
    self.bytesStaged = bytesStaged
    self.directWrites = directWrites
    self.flushes = flushes
    self.retiredFences = retiredFences
  }
}

/// Optional unified-memory direct buffer write hook bypassing staging chunk copies.
package protocol DirectStagingWriter: Sendable {
  func tryWriteBuffer(bufferID: UInt64, offset: Int, bytes: RawSpan) -> Bool
}

internal struct StagingChunk: ~Copyable {
  let id: UInt64
  var used: Int
  let recyclable: Bool
  var fence: UInt64
  var buffer: MappedStagingBuffer

  var capacity: Int { buffer.capacity }

  init(id: UInt64, capacity: Int, recyclable: Bool) {
    self.id = id
    self.used = 0
    self.recyclable = recyclable
    self.fence = 0
    self.buffer = MappedStagingBuffer(capacity: capacity)
  }
}

/// Reused mapped staging ring matching Rune's `rune-staging` architecture.
///
/// Allocates power-of-two mapped chunks starting at `128 KiB`, retains up to `keepChunks = 8` and
/// `keepBytes = 4 MiB` on GPU fence retirement, and aligns texture rows to `rowAlignment = 256`.
package struct StagingPool: ~Copyable {
  package static let defaultChunkBytes = 128 * 1024
  package static let keepChunks = 8
  package static let keepBytes = 4 * 1024 * 1024
  package static let rowAlignment = 256
  package static let copyBufferAlignment = 4
  package static let mapAlignment = 8

  private var active: UniqueArray<StagingChunk>
  private var free: UniqueArray<StagingChunk>
  private var inFlight: UniqueArray<StagingChunk>
  private var pending: [StagedCopy]
  private var nextChunkID: UInt64
  private var freeByteCount: Int
  private var pendingByteCount: Int
  package var directWriter: (any DirectStagingWriter)?
  package private(set) var stats: StagingStats

  package init(directWriter: (any DirectStagingWriter)? = nil) {
    self.active = UniqueArray(capacity: 4)
    self.free = UniqueArray(capacity: Self.keepChunks)
    self.inFlight = UniqueArray(capacity: 8)
    self.pending = []
    self.nextChunkID = 1
    self.freeByteCount = 0
    self.pendingByteCount = 0
    self.directWriter = directWriter
    self.stats = StagingStats()
  }

  package var activeChunkCount: Int { active.count }
  package var freeChunkCount: Int { free.count }
  package var inFlightChunkCount: Int { inFlight.count }
  package var retainedFreeBytes: Int { freeByteCount }
  package var pendingBytes: Int { pendingByteCount }

  /// Aligns a texture row byte width up to WebGPU's 256-byte `COPY_BYTES_PER_ROW_ALIGNMENT`.
  package static func paddedRowBytes(width: Int, bytesPerPixel: Int) -> Int {
    guard width > 0 && bytesPerPixel > 0 else { return 0 }
    let (raw, overflow) = width.multipliedReportingOverflow(by: bytesPerPixel)
    guard !overflow else { return 0 }
    return alignUpChecked(raw, to: rowAlignment) ?? 0
  }

  /// Strips trailing row padding from a 256-byte-aligned texture staging buffer.
  package static func unpadRows(
    _ data: [UInt8],
    rowBytes: Int,
    height: Int,
    paddedRow: Int
  ) -> [UInt8] {
    guard rowBytes > 0 && height > 0 && paddedRow >= rowBytes else { return [] }
    let (totalOut, totalOverflow) = rowBytes.multipliedReportingOverflow(by: height)
    var out: [UInt8] = []
    out.reserveCapacity(totalOverflow ? data.count : min(totalOut, data.count))
    for row in 0..<height {
      let (start, startOverflow) = row.multipliedReportingOverflow(by: paddedRow)
      guard !startOverflow else { break }
      let (end, endOverflow) = start.addingReportingOverflow(rowBytes)
      guard !endOverflow && end <= data.count else { break }
      out.append(contentsOf: data[start..<end])
    }
    return out
  }

  /// Stages raw bytes to `bufferID` at `offset`, or writes directly if unified memory accepts it.
  @discardableResult
  package mutating func writeBuffer(
    bufferID: UInt64,
    offset: Int = 0,
    bytes: RawSpan
  ) -> StagedCopy? {
    let rawCount = bytes.byteCount
    guard rawCount > 0, offset >= 0, offset % Self.copyBufferAlignment == 0 else { return nil }
    if let direct = directWriter,
      direct.tryWriteBuffer(bufferID: bufferID, offset: offset, bytes: bytes)
    {
      stats.directWrites &+= 1
      stats.writes &+= 1
      stats.bytesStaged &+= UInt64(rawCount)
      return nil
    }
    guard let stagedSize = Self.alignUpChecked(rawCount, to: Self.copyBufferAlignment) else {
      return nil
    }
    let (chunkIndex, chunkOffset) = acquireSpace(size: stagedSize, alignment: Self.mapAlignment)
    active[chunkIndex].buffer.write(at: chunkOffset, from: bytes)
    let trailingPad = stagedSize - rawCount
    if trailingPad > 0 {
      active[chunkIndex].buffer.zeroFill(at: chunkOffset + rawCount, count: trailingPad)
    }
    let copy = StagedCopy(
      chunkID: active[chunkIndex].id,
      sourceOffset: chunkOffset,
      byteCount: stagedSize,
      destination: .buffer(id: bufferID, offset: offset)
    )
    pending.append(copy)
    pendingByteCount += stagedSize
    stats.writes &+= 1
    stats.bytesStaged &+= UInt64(stagedSize)
    return copy
  }

  /// Zero-copy staging upload of a contiguous `Span<GPUInstance>`.
  @discardableResult
  package mutating func writeInstances(
    bufferID: UInt64,
    offset: Int = 0,
    instances: Span<GPUInstance>
  ) -> StagedCopy? {
    guard !instances.isEmpty else { return nil }
    let raw = unsafe instances.bytes
    return writeBuffer(bufferID: bufferID, offset: offset, bytes: raw)
  }

  /// Zero-copy staging upload of any `BitwiseCopyable` uniform value (e.g. `GlobalsUniform`).
  @discardableResult
  package mutating func writeUniform<Value: BitwiseCopyable>(
    bufferID: UInt64,
    offset: Int = 0,
    value: Value
  ) -> StagedCopy? {
    var copyValue = value
    return writeSingleBitwiseValue(bufferID: bufferID, offset: offset, value: &copyValue)
  }

  /// Stages a tightly packed `width × height` texture rectangle with 256-byte row alignment.
  @discardableResult
  package mutating func writeTextureRect(
    textureID: UInt64,
    x: Int,
    y: Int,
    width: Int,
    height: Int,
    bytesPerPixel: Int,
    bytes: RawSpan
  ) -> StagedCopy? {
    guard x >= 0 && y >= 0 && width > 0 && height > 0 && bytesPerPixel > 0 else { return nil }
    let (rowBytes, rowOverflow) = width.multipliedReportingOverflow(by: bytesPerPixel)
    guard !rowOverflow else { return nil }
    let (expectedInput, inputOverflow) = rowBytes.multipliedReportingOverflow(by: height)
    guard !inputOverflow && bytes.byteCount >= expectedInput else { return nil }
    let paddedRow = Self.paddedRowBytes(width: width, bytesPerPixel: bytesPerPixel)
    guard paddedRow >= rowBytes && paddedRow > 0 else { return nil }
    let (stagedSize, stagedOverflow) = paddedRow.multipliedReportingOverflow(by: height)
    guard !stagedOverflow && stagedSize > 0 else { return nil }
    let (chunkIndex, chunkOffset) = acquireSpace(size: stagedSize, alignment: Self.rowAlignment)
    if paddedRow == rowBytes {
      active[chunkIndex].buffer.writeRowSlice(
        at: chunkOffset, from: bytes, sourceOffset: 0, byteCount: expectedInput
      )
    } else {
      let rowPad = paddedRow - rowBytes
      for row in 0..<height {
        let dstRow = chunkOffset + row * paddedRow
        active[chunkIndex].buffer.writeRowSlice(
          at: dstRow, from: bytes, sourceOffset: row * rowBytes, byteCount: rowBytes
        )
        active[chunkIndex].buffer.zeroFill(at: dstRow + rowBytes, count: rowPad)
      }
    }
    let copy = StagedCopy(
      chunkID: active[chunkIndex].id,
      sourceOffset: chunkOffset,
      byteCount: stagedSize,
      destination: .textureRect(
        id: textureID, x: x, y: y, width: width, height: height, bytesPerRow: paddedRow)
    )
    pending.append(copy)
    pendingByteCount += stagedSize
    stats.writes &+= 1
    stats.bytesStaged &+= UInt64(stagedSize)
    return copy
  }

  /// Flushes all pending copies for `fence`, moving active chunks to the in-flight queue.
  package mutating func flush(fence: UInt64) -> [StagedCopy] {
    var drained: [StagedCopy] = []
    flush(fence: fence, into: &drained)
    return drained
  }

  /// Flushes all pending copies for `fence` into `output` by swapping buffers without CoW copies.
  package mutating func flush(fence: UInt64, into output: inout [StagedCopy]) {
    output.removeAll(keepingCapacity: true)
    swap(&output, &pending)
    pendingByteCount = 0
    while !active.isEmpty {
      var chunk = active.removeLast()
      chunk.fence = fence
      inFlight.append(chunk)
    }
    stats.flushes &+= 1
  }

  /// Retires all in-flight chunks with `fence <= completedFence` back into the free ring.
  package mutating func retire(completedFence: UInt64) {
    stats.retiredFences &+= 1
    var cursor = 0
    while cursor < inFlight.count {
      if inFlight[cursor].fence <= completedFence {
        if cursor != inFlight.count - 1 {
          inFlight.swapAt(cursor, inFlight.count - 1)
        }
        var chunk = inFlight.removeLast()
        chunk.used = 0
        chunk.fence = 0
        if chunk.recyclable && free.count < Self.keepChunks
          && freeByteCount + chunk.capacity <= Self.keepBytes
        {
          freeByteCount += chunk.capacity
          free.append(chunk)
        }
      } else {
        cursor += 1
      }
    }
  }

  /// Releases all idle free chunks while keeping active and in-flight chunks intact.
  package mutating func trim() {
    free.removeAll()
    freeByteCount = 0
  }

  /// Reads back staged bytes from an active or in-flight chunk for verification/testing.
  package func inspectStagedBytes(for copy: StagedCopy) -> [UInt8]? {
    for idx in 0..<active.count where active[idx].id == copy.chunkID {
      return active[idx].buffer.readBytes(at: copy.sourceOffset, count: copy.byteCount)
    }
    for idx in 0..<inFlight.count where inFlight[idx].id == copy.chunkID {
      return inFlight[idx].buffer.readBytes(at: copy.sourceOffset, count: copy.byteCount)
    }
    return nil
  }

  @safe
  private mutating func writeSingleBitwiseValue<Value: BitwiseCopyable>(
    bufferID: UInt64,
    offset: Int,
    value: inout Value
  ) -> StagedCopy? {
    var local = value
    return withUnsafeBytes(of: &local) { raw in
      let span = unsafe RawSpan(_unsafeBytes: raw)
      return writeBuffer(bufferID: bufferID, offset: offset, bytes: span)
    }
  }

  private mutating func acquireSpace(size: Int, alignment: Int) -> (chunkIndex: Int, offset: Int) {
    var activeIdx = 0
    while activeIdx < active.count {
      if let aligned = Self.alignUpChecked(active[activeIdx].used, to: alignment) {
        let (nextUsed, overflow) = aligned.addingReportingOverflow(size)
        if !overflow && nextUsed <= active[activeIdx].capacity {
          active[activeIdx].used = nextUsed
          return (activeIdx, aligned)
        }
      }
      activeIdx &+= 1
    }
    var bestFreeIndex: Int?
    var bestCapacity = Int.max
    var freeIdx = 0
    while freeIdx < free.count {
      let cap = free[freeIdx].capacity
      if cap >= size && cap < bestCapacity {
        bestCapacity = cap
        bestFreeIndex = freeIdx
      }
      freeIdx &+= 1
    }
    if let freeIdx = bestFreeIndex {
      if freeIdx != free.count - 1 {
        free.swapAt(freeIdx, free.count - 1)
      }
      var reused = free.removeLast()
      freeByteCount -= reused.capacity
      reused.used = size
      stats.recycledChunks &+= 1
      active.append(reused)
      return (active.count - 1, 0)
    }
    let allocSize = Self.chunkAllocationSize(for: size)
    let recyclable = allocSize <= Self.keepBytes
    var created = StagingChunk(id: nextChunkID, capacity: allocSize, recyclable: recyclable)
    nextChunkID &+= 1
    created.used = size
    stats.chunkAllocations &+= 1
    active.append(created)
    return (active.count - 1, 0)
  }

  @inlinable
  static func alignUpChecked(_ value: Int, to alignment: Int) -> Int? {
    guard value >= 0 else { return nil }
    guard alignment > 1 else { return value }
    let mask = alignment - 1
    let (sum, overflow) = value.addingReportingOverflow(mask)
    guard !overflow else { return nil }
    return sum & ~mask
  }

  @inlinable
  static func chunkAllocationSize(for requested: Int) -> Int {
    let target = max(defaultChunkBytes, requested)
    var size = defaultChunkBytes
    while size < target && size <= (Int.max >> 1) {
      size <<= 1
    }
    return max(size, target)
  }
}
