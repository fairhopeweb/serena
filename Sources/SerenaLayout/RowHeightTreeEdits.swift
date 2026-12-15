extension RowHeightTree {
  /// Holds at most two adjacent nodes during a split or join. A run takes one slot
  /// regardless of how many rows were inserted.
  private struct Batch: BitwiseCopyable {
    var level: Int
    var length = 0
    var entries = InlineArray<128, Entry>(repeating: Entry(value: 0))

    mutating func append(_ entry: Entry) {
      if level == 0, entry.height < 0, length > 0, entries[length - 1].height < 0 {
        entries[length - 1].value += entry.value
      } else {
        entries[length] = entry
        length += 1
      }
    }

    mutating func append(_ node: borrowing Node, slots: Range<Int>) {
      for i in slots { append(node.entries[i]) }
    }

    mutating func append(children: (Int, Int)) {
      append(Entry(value: children.0))
      if children.1 >= 0 { append(Entry(value: children.1)) }
    }
  }

  /// Detach whole subtrees in O(1). Allocation pops just one node and adds its children
  /// to the free list, distributing reclamation over subsequent bounded operations.
  private mutating func release(_ id: Int, withChildren: Bool = false) {
    guard id >= 0 else { return }
    if !withChildren { nodes[id].level = 0 }
    nodes[id].nextFree = free
    free = id
  }

  private mutating func allocate(_ node: borrowing Node) -> Int {
    guard free >= 0 else {
      nodes.append(copy node)
      return nodes.count - 1
    }
    let id = free
    free = nodes[id].nextFree
    if nodes[id].level > 0 {
      for i in 0..<nodes[id].length {
        let child = nodes[id].entries[i].value
        release(child, withChildren: true)
      }
    }
    nodes[id] = copy node
    return id
  }

  private mutating func store(_ batch: borrowing Batch, slots: Range<Int>) -> Int {
    guard !slots.isEmpty else { return -1 }
    if batch.level > 0, slots.count == 1 { return batch.entries[slots.lowerBound].value }
    var node = Node(level: batch.level, length: slots.count)
    node.summary.generation = generation
    for i in slots {
      let entry = batch.entries[i]
      node.entries[i - slots.lowerBound] = entry
      if batch.level == 0 {
        node.summary.include(entry)
      } else {
        node.summary.include(nodes[entry.value].summary)
      }
    }
    return allocate(node)
  }

  /// A non-root node stays at least half full. Overflow produces two equal-depth siblings.
  private mutating func pack(_ batch: borrowing Batch) -> (Int, Int) {
    if batch.length <= 64 { return (store(batch, slots: 0..<batch.length), -1) }
    let mid = batch.length / 2
    return (store(batch, slots: 0..<mid), store(batch, slots: mid..<batch.length))
  }

  private mutating func makeRoot(_ pair: (Int, Int)) -> Int {
    guard pair.1 >= 0 else { return pair.0 }
    var parent = Batch(level: nodes[pair.0].level + 1)
    parent.append(children: pair)
    return store(parent, slots: 0..<2)
  }

  private mutating func run(_ count: Int) -> Int {
    guard count > 0 else { return -1 }
    var leaf = Batch(level: 0)
    leaf.append(Entry(value: count))
    return store(leaf, slots: 0..<1)
  }

  /// Combine the adjacent edge of the taller tree with the shorter one. On ascent,
  /// absorb at most one overflow sibling per level.
  private mutating func merge(_ left: Int, _ right: Int) -> (Int, Int) {
    let a = nodes[left]
    let b = nodes[right]
    var batch = Batch(level: max(a.level, b.level))
    if a.level > b.level {
      batch.append(a, slots: 0..<(a.length - 1))
      batch.append(children: merge(a.entries[a.length - 1].value, right))
      release(left)
    } else if a.level < b.level {
      batch.append(children: merge(left, b.entries[0].value))
      batch.append(b, slots: 1..<b.length)
      release(right)
    } else {
      batch.append(a, slots: 0..<a.length)
      batch.append(b, slots: 0..<b.length)
      release(left)
      release(right)
    }
    return pack(batch)
  }

  private mutating func join(_ left: Int, _ right: Int) -> Int {
    if left < 0 { return right }
    if right < 0 { return left }
    let pair = merge(left, right)
    return makeRoot(pair)
  }

  private mutating func split(_ id: Int, before index: Int) -> (Int, Int) {
    guard id >= 0, index > 0 else { return (-1, id) }
    let node = nodes[id]
    guard index < node.summary.rows else { return (id, -1) }
    var within = index
    let slot = locate(id, at: &within)
    let entry = node.entries[slot]
    release(id)

    var left = Batch(level: node.level)
    var right = Batch(level: node.level)
    left.append(node, slots: 0..<slot)
    if node.level == 0 {
      if within > 0 { left.append(Entry(value: within)) }
      var remainder = entry
      remainder.value -= within
      right.append(remainder)
    }
    right.append(node, slots: (slot + 1)..<node.length)
    let prefix = store(left, slots: 0..<left.length)
    let suffix = store(right, slots: 0..<right.length)
    if node.level == 0 { return (prefix, suffix) }
    let (first, second) = split(entry.value, before: within)
    return (join(prefix, first), join(second, suffix))
  }

  mutating func splice(removing range: Range<Int>, inserting count: Int) {
    guard root >= 0 else { return }
    let (left, rest) = split(root, before: range.lowerBound)
    let (discarded, right) = split(rest, before: range.count)
    release(discarded, withChildren: true)
    let middle = run(count)
    let first = join(left, middle)
    root = join(first, right)
    if root >= 0, nodes[root].summary.floating == nodes[root].summary.rows {
      release(root, withChildren: true)
      root = -1
    }
  }

  mutating func measure(_ index: Int, height: Double, count: Int) {
    if root < 0 { root = run(count) }
    let pair = update(root, at: index, height: height)
    root = makeRoot(pair)
  }

  private mutating func update(_ id: Int, at index: Int, height: Double) -> (Int, Int) {
    let node = nodes[id]
    var within = index
    let slot = locate(id, at: &within)
    let entry = node.entries[slot]
    var batch = Batch(level: node.level)
    batch.append(node, slots: 0..<slot)
    if node.level == 0 {
      if within > 0 { batch.append(Entry(value: within)) }
      batch.append(Entry(value: 1, height: height, generation: generation))
      let tail = entry.value - within - 1
      if tail > 0 { batch.append(Entry(value: tail)) }
    } else {
      batch.append(children: update(entry.value, at: within, height: height))
    }
    batch.append(node, slots: (slot + 1)..<node.length)
    release(id)
    return pack(batch)
  }
}
