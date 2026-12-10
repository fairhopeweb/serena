private import SerenaCore
private import Synchronization

/// `@safe`, `Sendable`, zeroizing secret UTF-8 byte container.
///
/// Every secret byte lives in an explicitly owned raw buffer protected by `Synchronization.Mutex`
/// and is scrubbed via `ProcessMetrics.secureZero` on `clear()`, replacement, shrinkage,
/// reallocation, and `deinit`. `description` and `debugDescription` unconditionally return
/// `"<redacted>"`.
@safe
public final class SecretString: CustomStringConvertible, CustomDebugStringConvertible, Sendable {
  private struct Storage: Sendable {
    var baseBits: UInt = 0
    var count: Int = 0
    var capacity: Int = 0
    var wipedByteCount: Int = 0

    var pointer: UnsafeMutablePointer<UInt8>? {
      unsafe UnsafeMutablePointer<UInt8>(bitPattern: baseBits)
    }
  }

  private let storage: Mutex<Storage>
  private let onDeinitWipe: (@Sendable (Int) -> Void)?

  public var description: String { "<redacted>" }
  public var debugDescription: String { "<redacted>" }

  /// Current UTF-8 byte count.
  public var utf8Count: Int {
    storage.withLock { $0.count }
  }

  /// True when zero secret bytes are stored.
  public var isEmpty: Bool {
    storage.withLock { $0.count == 0 }
  }

  /// Cumulative number of secret bytes explicitly wiped via `ProcessMetrics.secureZero`.
  public var totalBytesWiped: Int {
    storage.withLock { $0.wipedByteCount }
  }

  public init() {
    self.storage = Mutex(Storage())
    self.onDeinitWipe = nil
  }

  public init(_ string: String) {
    self.storage = Mutex(Storage())
    self.onDeinitWipe = nil
    append(string)
  }

  public init(utf8Bytes: [UInt8]) {
    self.storage = Mutex(Storage())
    self.onDeinitWipe = nil
    append(utf8Bytes: utf8Bytes)
  }

  /// Moves UTF-8 bytes out of `bytes`, immediately zeroing and clearing the caller's array.
  public init(consumingUTF8Bytes bytes: inout [UInt8]) {
    self.storage = Mutex(Storage())
    self.onDeinitWipe = nil
    append(utf8Bytes: bytes)
    ProcessMetrics.secureZero(&bytes)
    bytes.removeAll(keepingCapacity: false)
  }

  internal init(_ string: String = "", onDeinitWipe: (@Sendable (Int) -> Void)?) {
    self.storage = Mutex(Storage())
    self.onDeinitWipe = onDeinitWipe
    if !string.isEmpty {
      append(string)
    }
  }

  deinit {
    let wiped = storage.withLock { state -> Int in
      let cleared = Self.wipeAndDeallocate(&state)
      return cleared
    }
    onDeinitWipe?(wiped)
  }

  /// Securely zeroes all stored secret bytes and resets `utf8Count` to `0`.
  public func clear() {
    storage.withLock { state in
      if let ptr = unsafe state.pointer, state.capacity > 0 {
        let raw = unsafe UnsafeMutableRawBufferPointer(start: ptr, count: state.capacity)
        unsafe ProcessMetrics.secureZero(raw)
        state.wipedByteCount &+= state.capacity
      }
      state.count = 0
    }
  }

  /// Appends UTF-8 bytes from `string` into the owned zeroizing buffer.
  public func append(_ string: String) {
    guard !string.isEmpty else { return }
    var temp = Array(string.utf8)
    defer { ProcessMetrics.secureZero(&temp) }
    append(utf8Bytes: temp)
  }

  /// Appends raw UTF-8 bytes into the owned zeroizing buffer.
  public func append(utf8Bytes bytes: [UInt8]) {
    guard !bytes.isEmpty else { return }
    bytes.withUnsafeBufferPointer { buf in
      let span = unsafe Span<UInt8>(_unsafeElements: buf)
      append(utf8Bytes: span)
    }
  }

  /// Appends raw UTF-8 bytes from a non-escaping `Span<UInt8>`.
  public func append(utf8Bytes span: Span<UInt8>) {
    let addCount = span.count
    guard addCount > 0 else { return }
    storage.withLock { state in
      let needed = state.count + addCount
      Self.ensureCapacity(&state, minimum: needed)
      guard let dst = unsafe state.pointer else { return }
      span.withUnsafeBytes { raw in
        guard let src = raw.baseAddress else { return }
        unsafe UnsafeMutableRawPointer(dst.advanced(by: state.count))
          .copyMemory(from: src, byteCount: addCount)
      }
      state.count = needed
    }
  }

  /// Deletes the final UTF-8 Unicode scalar and explicitly zeroes the vacated bytes.
  public func deleteBackward() {
    storage.withLock { state in
      guard state.count > 0, let ptr = unsafe state.pointer else { return }
      var newCount = state.count - 1
      while newCount > 0 && (unsafe ptr[newCount] & 0xC0) == 0x80 {
        newCount -= 1
      }
      let removed = state.count - newCount
      let tail = unsafe UnsafeMutableRawBufferPointer(
        start: ptr.advanced(by: newCount),
        count: removed
      )
      unsafe ProcessMetrics.secureZero(tail)
      state.wipedByteCount &+= removed
      state.count = newCount
    }
  }

  /// Replaces the entire secret contents with `string`, zeroing any prior or vacated bytes.
  public func replaceAll(with string: String) {
    var temp = Array(string.utf8)
    defer { ProcessMetrics.secureZero(&temp) }
    replaceAll(utf8Bytes: temp)
  }

  /// Replaces the entire secret contents with `bytes`, wiping any prior or vacated bytes.
  public func replaceAll(utf8Bytes bytes: [UInt8]) {
    storage.withLock { state in
      let newCount = bytes.count
      if newCount == 0 {
        if let ptr = unsafe state.pointer, state.capacity > 0 {
          let raw = unsafe UnsafeMutableRawBufferPointer(start: ptr, count: state.capacity)
          unsafe ProcessMetrics.secureZero(raw)
          state.wipedByteCount &+= state.capacity
        }
        state.count = 0
        return
      }
      Self.ensureCapacity(&state, minimum: newCount)
      guard let ptr = unsafe state.pointer else { return }
      let oldCount = state.count
      bytes.withUnsafeBytes { raw in
        guard let src = raw.baseAddress else { return }
        unsafe UnsafeMutableRawPointer(ptr).copyMemory(from: src, byteCount: newCount)
      }
      if oldCount > newCount {
        let vacated = oldCount - newCount
        let tail = unsafe UnsafeMutableRawBufferPointer(
          start: ptr.advanced(by: newCount),
          count: vacated
        )
        unsafe ProcessMetrics.secureZero(tail)
        state.wipedByteCount &+= vacated
      }
      state.count = newCount
    }
  }

  /// Replaces the entire secret contents, immediately wiping and clearing `bytes`.
  public func replaceAll(consumingUTF8Bytes bytes: inout [UInt8]) {
    replaceAll(utf8Bytes: bytes)
    ProcessMetrics.secureZero(&bytes)
    bytes.removeAll(keepingCapacity: false)
  }

  /// Borrows the stored secret UTF-8 bytes as a non-escaping `Span<UInt8>` without copying.
  public func withUTF8Span<R, E: Error>(
    _ body: (Span<UInt8>) throws(E) -> R
  ) throws(E) -> R {
    try storage.withLock { state throws(E) in
      let buf = unsafe UnsafeBufferPointer<UInt8>(start: state.pointer, count: state.count)
      let span = unsafe Span<UInt8>(_unsafeElements: buf)
      return try body(span)
    }
  }

  /// Constant-time equality comparison against another `SecretString`.
  public func constantTimeEquals(_ other: SecretString) -> Bool {
    if self === other { return true }
    let firstFirst = ObjectIdentifier(self) < ObjectIdentifier(other)
    let first = firstFirst ? self : other
    let second = firstFirst ? other : self
    return first.storage.withLock { a in
      second.storage.withLock { b in
        unsafe Self.ctCompare(
          aPtr: a.pointer,
          aCount: a.count,
          bPtr: b.pointer,
          bCount: b.count
        )
      }
    }
  }

  /// Constant-time equality comparison against raw UTF-8 bytes.
  public func constantTimeEquals(utf8 bytes: [UInt8]) -> Bool {
    storage.withLock { state in
      bytes.withUnsafeBufferPointer { buf in
        unsafe Self.ctCompare(
          aPtr: state.pointer,
          aCount: state.count,
          bPtr: buf.baseAddress,
          bCount: buf.count
        )
      }
    }
  }

  /// Constant-time equality comparison against a plain `String`.
  public func constantTimeEquals(_ other: String) -> Bool {
    var bytes = Array(other.utf8)
    defer { ProcessMetrics.secureZero(&bytes) }
    return constantTimeEquals(utf8: bytes)
  }

  // MARK: - Private Memory Helpers

  private static func ensureCapacity(_ state: inout Storage, minimum: Int) {
    guard minimum > state.capacity else { return }
    let nextCap = max(minimum, max(state.capacity * 2, 32))
    let newPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: nextCap)
    if let oldPtr = unsafe state.pointer {
      if state.count > 0 {
        unsafe newPtr.initialize(from: oldPtr, count: state.count)
      }
      if state.capacity > 0 {
        let oldRaw = unsafe UnsafeMutableRawBufferPointer(start: oldPtr, count: state.capacity)
        unsafe ProcessMetrics.secureZero(oldRaw)
        state.wipedByteCount &+= state.capacity
      }
      unsafe oldPtr.deallocate()
    }
    state.baseBits = UInt(bitPattern: newPtr)
    state.capacity = nextCap
  }

  private static func wipeAndDeallocate(_ state: inout Storage) -> Int {
    guard let ptr = unsafe state.pointer else {
      state.count = 0
      state.capacity = 0
      return 0
    }
    let cap = state.capacity
    if cap > 0 {
      let raw = unsafe UnsafeMutableRawBufferPointer(start: ptr, count: cap)
      unsafe ProcessMetrics.secureZero(raw)
      state.wipedByteCount &+= cap
    }
    unsafe ptr.deallocate()
    state.baseBits = 0
    state.count = 0
    state.capacity = 0
    return cap
  }

  private static func ctCompare(
    aPtr: UnsafePointer<UInt8>?,
    aCount: Int,
    bPtr: UnsafePointer<UInt8>?,
    bCount: Int
  ) -> Bool {
    var diff: UInt = UInt(bitPattern: aCount ^ bCount)
    let maxLen = max(aCount, bCount)
    var i = 0
    while i < maxLen {
      let aByte: UInt8 =
        if let a = unsafe aPtr, i < aCount { unsafe a[i] } else { 0 }
      let bByte: UInt8 =
        if let b = unsafe bPtr, i < bCount { unsafe b[i] } else { 0 }
      diff |= UInt(aByte ^ bByte)
      i += 1
    }
    return diff == 0
  }
}
