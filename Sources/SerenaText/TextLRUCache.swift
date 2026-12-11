/// Pure-Swift O(1) doubly-linked LRU cache backed by an index-addressed slot pool with
/// free-list recycling, zero `unsafe` pointers, and full `Sendable` conformance.
internal struct TextLRUCache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
  private static var none: Int { -1 }

  private struct Node: Sendable {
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
  internal private(set) var totalBytes: Int = 0

  internal var count: Int { indexByKey.count }

  /// Retrieves the cached value for `key` and promotes it to the MRU head in O(1).
  internal mutating func get(_ key: Key) -> Value? {
    guard let idx = indexByKey[key], let node = slots[idx] else {
      return nil
    }
    moveToFront(idx)
    return node.value
  }

  /// Inserts or updates `value` for `key` at the MRU head and evicts LRU entries from the tail
  /// in O(1) per eviction until entry and byte budgets are satisfied (always preserving `key`).
  @discardableResult
  internal mutating func insert(
    _ value: Value,
    forKey key: Key,
    byteSize: Int,
    maxEntries: Int,
    maxBytes: Int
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
  internal mutating func insert(
    _ value: Value,
    forKey key: Key,
    byteSize: Int,
    maxEntries: Int,
    maxBytes: Int,
    onEvict: (Key, Value) -> Void
  ) -> Int {
    let safeBytes = max(byteSize, 0)
    if let existingIdx = indexByKey[key], var node = slots[existingIdx] {
      totalBytes -= node.byteSize
      node.value = value
      node.byteSize = safeBytes
      slots[existingIdx] = node
      totalBytes += safeBytes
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
      totalBytes += safeBytes
    }
    return evictToBudget(maxEntries: maxEntries, maxBytes: maxBytes, onEvict: onEvict)
  }

  /// Empties all entries while optionally preserving backing storage capacity.
  internal mutating func removeAll(keepingCapacity: Bool = true) {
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
    while indexByKey.count > 1 && (indexByKey.count > maxEntries || totalBytes > maxBytes) {
      let victimIdx = tail
      guard victimIdx != Self.none, victimIdx != head, let victim = slots[victimIdx] else {
        break
      }
      unlink(victimIdx)
      indexByKey.removeValue(forKey: victim.key)
      totalBytes -= victim.byteSize
      slots[victimIdx] = nil
      freeSlots.append(victimIdx)
      onEvict(victim.key, victim.value)
      evicted += 1
    }
    return evicted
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
