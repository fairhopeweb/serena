/// Compact 8-byte copy-on-write value box for rarely populated ("cold") struct fields.
///
/// Occupies a single optional object reference inline (`MemoryLayout<Cold<Value>>.size == 8` on
/// 64-bit targets), incurring zero heap allocation while `nil` and cloning via
/// `isKnownUniquelyReferenced` only when mutating a shared box.
package struct Cold<Value> {
  @usableFromInline
  internal final class Storage {
    @usableFromInline
    internal var value: Value

    @inlinable
    internal init(_ value: Value) {
      self.value = value
    }
  }

  @usableFromInline
  internal var storage: Storage?

  /// Creates an unallocated (`nil`) cold box with zero heap allocation.
  @inlinable
  package init() {
    self.storage = nil
  }

  /// Creates an allocated cold box wrapping `value`.
  @inlinable
  package init(_ value: Value) {
    self.storage = Storage(value)
  }

  /// Creates a cold box from an optional value (`nil` allocates nothing).
  @inlinable
  package init(optional value: Value?) {
    if let value {
      self.storage = Storage(value)
    } else {
      self.storage = nil
    }
  }

  /// Whether heap storage is currently allocated.
  @inlinable
  package var isAllocated: Bool {
    storage != nil
  }

  /// The boxed value, or `nil` when unallocated.
  @inlinable
  package var value: Value? {
    get { storage?.value }
    set {
      if let newValue {
        if isKnownUniquelyReferenced(&storage), let box = storage {
          box.value = newValue
        } else {
          storage = Storage(newValue)
        }
      } else {
        storage = nil
      }
    }
  }

  /// Returns whether `self` and `other` point to the identical backing box (or are both `nil`).
  @inlinable
  package func sharesStorage(with other: Self) -> Bool {
    storage === other.storage
  }

  /// Reads the boxed value, or evaluates `defaultValue` without allocating when `nil`.
  @inlinable
  package func valueOr(_ defaultValue: @autoclosure () -> Value) -> Value {
    storage?.value ?? defaultValue()
  }

  /// Borrows the payload or a shared default for field access without copying the aggregate.
  @inlinable
  @inline(__always)
  package subscript(or defaultValue: Value) -> Value {
    _read {
      if let storage {
        yield storage.value
      } else {
        yield defaultValue
      }
    }
  }

  /// Mutates the boxed value in place via copy-on-write, allocating from `defaultValue` first
  /// when currently `nil`.
  @inlinable
  @discardableResult
  package mutating func mutate<R>(
    default defaultValue: @autoclosure () -> Value,
    _ body: (inout Value) -> R
  ) -> R {
    if isKnownUniquelyReferenced(&storage), let box = storage {
      return body(&box.value)
    }
    let box = Storage(storage?.value ?? defaultValue())
    storage = box
    return body(&box.value)
  }

  /// Mutates the boxed value via copy-on-write only if already allocated; returns `nil` without
  /// allocating otherwise.
  @inlinable
  @discardableResult
  package mutating func mutateIfAllocated<R>(_ body: (inout Value) -> R) -> R? {
    guard storage != nil else {
      return nil
    }
    if !isKnownUniquelyReferenced(&storage), let current = storage?.value {
      storage = Storage(current)
    }
    guard let box = storage else {
      return nil
    }
    return body(&box.value)
  }

  /// Releases backing storage, returning to the zero-allocation `nil` state.
  @inlinable
  package mutating func clear() {
    storage = nil
  }

  /// Releases backing storage when `isDefault(value)` returns `true`.
  @inlinable
  package mutating func clearIfDefault(_ isDefault: (Value) -> Bool) {
    if let box = storage, isDefault(box.value) {
      storage = nil
    }
  }
}

extension Cold: @unchecked Sendable where Value: Sendable {}

extension Cold: Equatable where Value: Equatable {
  @inlinable
  package static func == (lhs: Self, rhs: Self) -> Bool {
    switch (lhs.storage, rhs.storage) {
    case (nil, nil):
      return true
    case (let lhsBox?, let rhsBox?):
      return lhsBox.value == rhsBox.value
    default:
      return false
    }
  }
}

extension Cold: Hashable where Value: Hashable {
  @inlinable
  package func hash(into hasher: inout Hasher) {
    hasher.combine(storage?.value)
  }
}
