#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif os(Windows)
  private import ucrt
#elseif canImport(WASILibc)
  private import WASILibc
#endif

/// One CPU mirror per physical vertex buffer. The frame borrows the updated array for draw
/// scheduling, so neither a separate staging copy nor a per-frame snapshot is needed.
@safe
package final class GPUInstanceUpload {
  package private(set) var instances: [GPUInstance] = []
  private var sourceCount: Int?

  package init() {}

  package func invalidate(releasingStorage: Bool = false) {
    sourceCount = nil
    if releasingStorage { instances.removeAll() }
  }

  /// Call only once the destination buffer is writable. The writer consumes each byte slice
  /// synchronously. Failed submissions must invalidate the mirror before reuse.
  package func upload(
    _ source: Span<GPUInstance>, composites: borrowing [GPUInstance],
    write: (Int, RawSpan) -> Void
  ) -> Int {
    // Empty Array storage is not guaranteed to meet GPUInstance's SIMD alignment.
    let tail: Span<GPUInstance> = composites.isEmpty ? .init() : composites.span
    let count = source.count + tail.count
    guard count > 0 else {
      instances.removeAll(keepingCapacity: true)
      sourceCount = nil
      return 0
    }
    let stride = MemoryLayout<GPUInstance>.stride
    var changes = InstanceChanges()
    guard sourceCount == source.count, instances.count == count,
      changes.collect(source, against: instances.span, offset: 0),
      changes.collect(tail, against: instances.span, offset: source.count)
    else {
      instances.removeAll(keepingCapacity: true)
      instances.reserveCapacity(count)
      source.withUnsafeBufferPointer { unsafe instances.append(contentsOf: $0) }
      tail.withUnsafeBufferPointer { unsafe instances.append(contentsOf: $0) }
      sourceCount = source.count
      Self.emit(instances, 0..<count, write)
      return count * stride
    }

    var uploaded = 0
    for index in 0..<changes.count {
      let range = changes.ranges[index]
      for i in range {
        instances[i] = i < source.count ? source[i] : tail[i - source.count]
      }
      Self.emit(instances, range, write)
      uploaded += range.count * stride
    }
    return uploaded
  }

  private static func emit(
    _ records: borrowing [GPUInstance], _ range: Range<Int>, _ write: (Int, RawSpan) -> Void
  ) {
    write(
      range.lowerBound * MemoryLayout<GPUInstance>.stride,
      unsafe records.span.extracting(range).bytes)
  }
}

/// Limit queue writes even for highly fragmented edits. Compare whole blocks first, then
/// refine only dirty blocks to exact records. The 128-byte shader ABI has no padding;
/// numeric equality would mishandle signed zero and packed NaN payloads.
@safe
private struct InstanceChanges {
  var ranges: InlineArray<16, Range<Int>> = .init(repeating: 0..<0)
  var count = 0
  private var moved = false
  private var changed = 0

  mutating func collect(
    _ source: Span<GPUInstance>, against previous: Span<GPUInstance>, offset: Int
  ) -> Bool {
    guard !source.isEmpty else { return true }
    let stride = MemoryLayout<GPUInstance>.stride
    return source.withUnsafeBufferPointer { current in
      previous.withUnsafeBufferPointer { old in
        guard let lhs = current.baseAddress, let rhs = old.baseAddress else { return false }
        var start = 0
        while start < source.count {
          let end = min(start + 32, source.count)
          if unsafe memcmp(
            lhs.advanced(by: start), rhs.advanced(by: offset + start), (end - start) * stride
          ) != 0 {
            for i in start..<end {
              let index = i + offset
              if unsafe memcmp(lhs.advanced(by: i), rhs.advanced(by: index), stride) == 0 {
                continue
              }
              // Prefer one bulk copy to rewriting dense animations record by record.
              changed += 1
              if changed > max(8, previous.count / 4) { return false }
              // A kind change or multiple displaced primitives may indicate a reorder or
              // list jump. Stable positions are always verified by bytes, never a hash.
              if source[i].params.y != previous[index].params.y { return false }
              if source[i].rect != previous[index].rect {
                if moved { return false }
                moved = true
              }
              if count > 0, ranges[count - 1].upperBound == index {
                ranges[count - 1] = ranges[count - 1].lowerBound..<(index + 1)
              } else {
                guard count < ranges.count else { return false }
                ranges[count] = index..<(index + 1)
                count += 1
              }
            }
          }
          start = end
        }
        return true
      }
    }
  }
}
