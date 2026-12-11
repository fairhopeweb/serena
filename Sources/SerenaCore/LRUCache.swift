/// Pure-Swift O(1) doubly-linked LRU cache backed by an index-addressed slot pool with
/// free-list recycling and zero `unsafe` pointers.
package struct LRUCache<Key: Hashable, Value> {
  private static var none: Int { -1 }

  fileprivate struct Node {
    var key: Key
    var value: Value
    var byteSize: Int
    var prev: Int
    var next: Int
  }

  private var slots: [Node?] = []
  private var freeSlots: [Int] = []
  private var indexByKey: [Key: Int] = [:]
  private var head: Int = -1
  private var tail: Int = -1

  /// Total tracked byte footprint across all entries currently stored in the cache.
  package private(set) var totalBytes: Int = 0

  /// Number of entries currently stored in the cache.
  package var count: Int { indexByKey.count }

  /// Whether the cache contains zero entries.
  package var isEmpty: Bool { indexByKey.isEmpty }

  /// Creates an empty LRU cache.
  package init() {}

  /// Retrieves the cached value for `key` and promotes it to the MRU head in O(1).
  package mutating func get(_ key: Key) -> Value? {
    guard let idx = indexByKey[key], let node = slots[idx] else {
      return nil
    }
    moveToFront(idx)
    return node.value
  }

  /// Returns the cached value for `key` without modifying recency order.
  package func peek(_ key: Key) -> Value? {
    guard let idx = indexByKey[key], let node = slots[idx] else {
      return nil
    }
    return node.value
  }

  /// Inserts or updates `value` for `key` at the MRU head and evicts LRU entries from the tail
  /// in O(1) per eviction until entry and byte budgets are satisfied (always preserving `key`).
  @discardableResult
  package mutating func insert(
    _ value: Value,
    forKey key: Key,
    byteSize: Int = 0,
    maxEntries: Int,
    maxBytes: Int = Int.max
  ) -> Int {
    insert(
      value,
      forKey: key,
      byteSize: byteSize,
      maxEntries: maxEntries,
      maxBytes: maxBytes,
      onEvict: { _, _ in }
    )
  }

  /// Inserts or updates `value` for `key` and invokes `onEvict` for each evicted `(key, value)`.
  @discardableResult
  package mutating func insert(
    _ value: Value,
    forKey key: Key,
    byteSize: Int = 0,
    maxEntries: Int,
    maxBytes: Int = Int.max,
    onEvict: (Key, Value) -> Void
  ) -> Int {
    let safeBytes = max(byteSize, 0)
    if let existingIdx = indexByKey[key], var node = slots[existingIdx] {
      totalBytes = max(totalBytes - node.byteSize, 0)
      node.value = value
      node.byteSize = safeBytes
      slots[existingIdx] = node
      totalBytes = Self.saturatingAdd(totalBytes, safeBytes)
      moveToFront(existingIdx)
    } else {
      let idx: Int
      let fresh = Node(key: key, value: value, byteSize: safeBytes, prev: Self.none, next: head)
      if let recycled = freeSlots.popLast() {
        idx = recycled
        slots[idx] = fresh
      } else {
        idx = slots.count
        slots.append(fresh)
      }
      if head != Self.none {
        slots[head]?.prev = idx
      } else {
        tail = idx
      }
      head = idx
      indexByKey[key] = idx
      totalBytes = Self.saturatingAdd(totalBytes, safeBytes)
    }
    return evictToBudget(maxEntries: maxEntries, maxBytes: maxBytes, onEvict: onEvict)
  }

  /// Removes and returns the cached value for `key` in O(1), or `nil` when absent.
  @discardableResult
  package mutating func removeValue(forKey key: Key) -> Value? {
    guard let idx = indexByKey.removeValue(forKey: key), let removed = slots[idx] else {
      return nil
    }
    unlink(idx)
    totalBytes = max(totalBytes - removed.byteSize, 0)
    slots[idx] = nil
    freeSlots.append(idx)
    return removed.value
  }

  /// Empties all entries while optionally preserving backing storage capacity.
  package mutating func removeAll(keepingCapacity: Bool = true) {
    slots.removeAll(keepingCapacity: keepingCapacity)
    freeSlots.removeAll(keepingCapacity: keepingCapacity)
    indexByKey.removeAll(keepingCapacity: keepingCapacity)
    head = Self.none
    tail = Self.none
    totalBytes = 0
  }

  private mutating func evictToBudget(
    maxEntries: Int,
    maxBytes: Int,
    onEvict: (Key, Value) -> Void
  ) -> Int {
    var evicted = 0
    let entryCap = max(maxEntries, 1)
    let byteCap = max(maxBytes, 0)
    while indexByKey.count > 1 && (indexByKey.count > entryCap || totalBytes > byteCap) {
      let victimIdx = tail
      guard victimIdx != Self.none, victimIdx != head, let victim = slots[victimIdx] else {
        break
      }
      unlink(victimIdx)
      indexByKey.removeValue(forKey: victim.key)
      totalBytes = max(totalBytes - victim.byteSize, 0)
      slots[victimIdx] = nil
      freeSlots.append(victimIdx)
      onEvict(victim.key, victim.value)
      evicted += 1
    }
    return evicted
  }

  private static func saturatingAdd(_ lhs: Int, _ rhs: Int) -> Int {
    let (sum, overflow) = lhs.addingReportingOverflow(rhs)
    return overflow ? Int.max : sum
  }

  private mutating func unlink(_ idx: Int) {
    guard let node = slots[idx] else { return }
    let prevIdx = node.prev
    let nextIdx = node.next
    if prevIdx != Self.none {
      slots[prevIdx]?.next = nextIdx
    } else {
      head = nextIdx
    }
    if nextIdx != Self.none {
      slots[nextIdx]?.prev = prevIdx
    } else {
      tail = prevIdx
    }
    slots[idx]?.prev = Self.none
    slots[idx]?.next = Self.none
  }

  private mutating func moveToFront(_ idx: Int) {
    guard idx != head else { return }
    unlink(idx)
    slots[idx]?.prev = Self.none
    slots[idx]?.next = head
    if head != Self.none {
      slots[head]?.prev = idx
    } else {
      tail = idx
    }
    head = idx
  }
}

extension LRUCache.Node: Sendable where Key: Sendable, Value: Sendable {}
extension LRUCache: Sendable where Key: Sendable, Value: Sendable {}
