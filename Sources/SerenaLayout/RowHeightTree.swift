/// Fanout-64 B+ tree. A leaf slot represents either a measurement or a run of arbitrary
/// length at the shared estimate. Splits and joins edit only the two boundary paths.
internal struct RowHeightTree: ~Copyable {
  struct Entry: BitwiseCopyable {
    /// A row count in a leaf, a child arena index in an interior node.
    var value: Int
    var height: Double = -1
    var generation: UInt64 = 0
  }

  struct Summary: BitwiseCopyable {
    var rows = 0
    var floating = 0
    var assignedHeight = 0.0
    var measuredCount = 0
    var measuredHeightSum = 0.0
    var generation: UInt64

    func extent(estimate: Double, spacing: Double) -> Double {
      assignedHeight + Double(floating) * estimate + Double(rows) * spacing
    }

    mutating func include(_ child: Summary) {
      rows += child.rows
      floating += child.floating
      assignedHeight += child.assignedHeight
      if generation == child.generation {
        measuredCount += child.measuredCount
        measuredHeightSum += child.measuredHeightSum
      }
    }

    mutating func include(_ entry: Entry) {
      rows += entry.value
      if entry.height < 0 {
        floating += entry.value
      } else {
        assignedHeight += entry.height
        if generation == entry.generation {
          measuredCount += 1
          measuredHeightSum += entry.height
        }
      }
    }
  }

  struct Node: BitwiseCopyable {
    var level: Int
    var length = 0
    var summary = Summary(generation: 0)
    var nextFree = -1
    var entries = InlineArray<64, Entry>(repeating: Entry(value: 0))
  }

  var nodes = UniqueArray<Node>()
  var root = -1
  var free = -1
  // The upper bits disambiguate measurements across wraps of the exposed UInt32 stamp.
  var generation: UInt64 = 1

  var current: Summary {
    guard root >= 0, nodes[root].summary.generation == generation else {
      return Summary(generation: generation)
    }
    return nodes[root].summary
  }

  func row(at index: Int) -> Entry {
    var id = root
    var remaining = index
    while true {
      let slot = locate(id, at: &remaining)
      let entry = nodes[id].entries[slot]
      if nodes[id].level == 0 { return entry }
      id = entry.value
    }
  }

  func locate(_ id: Int, at index: inout Int) -> Int {
    for slot in 0..<nodes[id].length {
      let value = nodes[id].entries[slot].value
      let count = nodes[id].level == 0 ? value : nodes[value].summary.rows
      if index < count { return slot }
      index -= count
    }
    preconditionFailure("Row outside subtree")
  }

  /// Prefix sums and inverse seeks visit siblings in identical order, including rounding.
  func prefix(_ index: Int, estimate: Double, spacing: Double) -> Double {
    var id = root
    var remaining = index
    var result = 0.0
    while nodes[id].level > 0 {
      for slot in 0..<nodes[id].length {
        let child = nodes[id].entries[slot].value
        let summary = nodes[child].summary
        if remaining < summary.rows {
          id = child
          break
        }
        remaining -= summary.rows
        result += summary.extent(estimate: estimate, spacing: spacing)
      }
    }
    for slot in 0..<nodes[id].length where remaining > 0 {
      let entry = nodes[id].entries[slot]
      let take = min(entry.value, remaining)
      let height = entry.height < 0 ? estimate : entry.height
      result += Double(take) * (height + spacing)
      remaining -= take
    }
    return result
  }

  func index(at y: Double, estimate: Double, spacing: Double) -> Int {
    var id = root
    var index = 0
    var sum = 0.0
    while nodes[id].level > 0 {
      var next = -1
      for slot in 0..<nodes[id].length {
        let child = nodes[id].entries[slot].value
        let summary = nodes[child].summary
        let end = sum + summary.extent(estimate: estimate, spacing: spacing)
        if y < end {
          next = child
          break
        }
        sum = end
        index += summary.rows
      }
      if next < 0 { return index }
      id = next
    }
    for slot in 0..<nodes[id].length {
      let entry = nodes[id].entries[slot]
      let height = entry.height < 0 ? estimate : entry.height
      let stride = height + spacing
      let end = sum + Double(entry.value) * stride
      if y < end {
        var lo = 0
        var hi = entry.value
        while hi - lo > 1 {
          let mid = lo + (hi - lo) / 2
          if sum + Double(mid) * stride <= y { lo = mid } else { hi = mid }
        }
        return index + lo
      }
      sum = end
      index += entry.value
    }
    return index
  }

  func visit(_ id: Int, at start: Int, body: (Int, Double) -> Void) {
    guard id >= 0, nodes[id].summary.generation == generation,
      nodes[id].summary.measuredCount > 0
    else { return }
    var index = start
    for slot in 0..<nodes[id].length {
      let entry = nodes[id].entries[slot]
      if nodes[id].level == 0 {
        if entry.generation == generation && entry.height >= 0 { body(index, entry.height) }
        index += entry.value
      } else {
        visit(entry.value, at: index, body: body)
        index += nodes[entry.value].summary.rows
      }
    }
  }
}
