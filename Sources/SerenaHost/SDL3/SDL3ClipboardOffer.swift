internal import CSDL3
internal import SerenaHostSPI
private import Synchronization

/// SDL may run cleanup before SetClipboardData returns false, keep the callbacks installed,
/// or never install them. The opaque ID is never dereferenced. Removing its one retain makes
/// both duplicate cleanup and a late request after failed publication harmless.
@safe
private struct ClipboardPublication {
  private struct Registry: Sendable {
    var nextID: UInt = 1
    var retains: [UInt: UInt] = [:]
  }

  private static let registry = Mutex(Registry())
  let id: UInt

  static func register(_ offer: SDL3ClipboardOffer) -> Self {
    let bits = unsafe UInt(bitPattern: Unmanaged.passRetained(offer).toOpaque())
    return registry.withLock { state in
      let id = state.nextID
      state.nextID += 1
      state.retains[id] = bits
      return Self(id: id)
    }
  }

  var offer: SDL3ClipboardOffer? {
    Self.registry.withLock { state in
      guard let bits = state.retains[id], let context = unsafe UnsafeRawPointer(bitPattern: bits)
      else { return nil }
      return unsafe Unmanaged<SDL3ClipboardOffer>.fromOpaque(context).takeUnretainedValue()
    }
  }

  func retire() {
    let bits = Self.registry.withLock { $0.retains.removeValue(forKey: id) }
    guard let bits, let context = unsafe UnsafeRawPointer(bitPattern: bits) else { return }
    unsafe Unmanaged<SDL3ClipboardOffer>.fromOpaque(context).release()
  }
}

/// SDL copies MIME names, but borrows callback data until it releases the offer. Keep stable
/// storage across requests and transfer exactly one retained reference to SDL on success.
@safe
internal final class SDL3ClipboardOffer {
  private let buffers: [String: UnsafeMutableRawBufferPointer]
  private static let concealed = "application/x-serena-concealed"

  init(_ payload: ClipboardPayload) {
    var values: [String: UnsafeMutableRawBufferPointer] = unsafe [:]
    var representations = payload.representations
    if payload.isConcealed { representations[.custom(Self.concealed)] = [1] }
    for (type, bytes) in representations {
      let name = type.mimeString
      guard !name.isEmpty, !name.utf8.contains(0), unsafe values[name] == nil else { continue }
      let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes.count, alignment: 1)
      unsafe buffer.copyBytes(from: bytes)
      unsafe values[name] = buffer
    }
    unsafe self.buffers = values
  }

  deinit {
    let keys = unsafe Array(buffers.keys)
    for key in keys { unsafe buffers[key]?.deallocate() }
  }

  func install(using procs: SDL3NativeProcs) -> Bool {
    unsafe install(
      set: { data, cleanup, context, names in
        unsafe procs.setClipboardData(data, cleanup, context, names.baseAddress, names.count)
      },
      clear: { _ = procs.clearClipboardData() }
    )
  }

  func install(
    set: (
      @escaping SerenaSDLClipboardDataCallback, @escaping SerenaSDLClipboardCleanupCallback,
      UnsafeMutableRawPointer?, UnsafeBufferPointer<UnsafePointer<CChar>?>
    ) -> Bool,
    clear: () -> Void
  ) -> Bool {
    let names = unsafe buffers.keys.map { name in
      let bytes = name.utf8CString
      let memory = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count)
      let buffer = unsafe UnsafeMutableBufferPointer(start: memory, count: bytes.count)
      _ = unsafe buffer.initialize(from: bytes)
      return unsafe UnsafePointer<CChar>?(memory)
    }
    defer {
      let count = unsafe names.count
      for index in 0..<count { unsafe names[index]?.deallocate() }
    }
    guard unsafe !names.isEmpty else { return false }
    let publication = ClipboardPublication.register(self)
    let installed = names.withUnsafeBufferPointer { pointers in
      unsafe set(
        { context, type, size in
          unsafe size?.pointee = 0
          guard let context = unsafe context, let type = unsafe type,
            let offer = ClipboardPublication(id: UInt(bitPattern: context)).offer,
            let buffer = unsafe offer.buffers[String(cString: type)]
          else { return nil }
          unsafe size?.pointee = buffer.count
          return UnsafeRawPointer(buffer.baseAddress)
        },
        { context in
          guard let context = unsafe context else { return }
          ClipboardPublication(id: UInt(bitPattern: context)).retire()
        },
        UnsafeMutableRawPointer(bitPattern: publication.id), pointers
      )
    }
    if !installed, publication.offer != nil {
      // Cancel an installed callback before reclaiming the retain in the never-installed case.
      clear()
      publication.retire()
    }
    return installed
  }

  static func read(using procs: SDL3NativeProcs, includeData: Bool) -> ClipboardSnapshot {
    var count = 0
    var payload = ClipboardPayload()
    var types: Set<ClipboardMIME> = []
    guard let names = unsafe procs.getClipboardMimeTypes(&count) else {
      return .init(payload: payload)
    }
    defer { unsafe procs.free(names) }
    var remaining = 128 * 1024 * 1024
    for index in 0..<min(256, max(0, count)) {
      guard let name = unsafe names[index] else { continue }
      let raw = unsafe String(cString: name)
      if raw == concealed {
        payload.isConcealed = true
        continue
      }
      let type = ClipboardMIME(mimeString: raw)
      types.insert(type)
      guard includeData || type == .plainText, payload.data(for: type) == nil,
        unsafe procs.hasClipboardData(name)
      else { continue }
      var size = 0
      guard let bytes = unsafe procs.getClipboardData(name, &size) else { continue }
      defer { unsafe procs.free(bytes) }
      guard size >= 0, size <= remaining else { continue }
      payload.set(unsafe Array(UnsafeRawBufferPointer(start: bytes, count: size)), for: type)
      remaining -= size
    }
    return .init(payload: payload, types: types.sorted { $0.mimeString < $1.mimeString })
  }
}

extension SDL3Driver {
  func offerClipboard(_ payload: ClipboardPayload) -> Bool {
    withExtendedLifetime(box) {
      if payload.isEmpty { return procs.clearClipboardData() }
      return SDL3ClipboardOffer(payload).install(using: procs)
    }
  }

  func readClipboard(includeData: Bool) -> ClipboardSnapshot {
    withExtendedLifetime(box) {
      SDL3ClipboardOffer.read(using: procs, includeData: includeData)
    }
  }
}
