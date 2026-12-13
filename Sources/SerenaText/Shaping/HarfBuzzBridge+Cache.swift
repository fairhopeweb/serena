internal import SerenaCore
import Synchronization

internal enum HarfBuzzFontCacheKey: Hashable, Sendable {
  case explicit(id: UInt64, byteCount: Int, faceIndex: UInt32, variationsHash: UInt64)
  case contentHash(
    hashLo: UInt64, hashHi: UInt64, byteCount: Int, faceIndex: UInt32, variationsHash: UInt64
  )
}

/// The lock protects lookup and insertion only. Construct fonts and release evicted handles
/// outside the lock; active shaping calls keep their own strong references.
internal struct HarfBuzzFontCache<Font: ~Copyable>: ~Copyable, Sendable {
  /// Construction transfers one owned font to its mutex. A borrow cannot outlive the lock;
  /// the last reference to the entry releases the font, even if it lost an insertion race.
  final class Entry: Sendable {
    private let font: Mutex<Font>

    fileprivate init(_ font: consuming sending Font) {
      self.font = Mutex(font)
    }

    func withFont<Result: Sendable>(_ body: (borrowing Font) -> Result) -> Result {
      font.withLock { body($0) }
    }
  }

  internal struct State: Sendable {
    var entries = LRUCache<HarfBuzzFontCacheKey, Entry>()
    var hits: UInt64 = 0
    var misses: UInt64 = 0
  }

  private let state = Mutex(State())
  private let capacity: Int

  init(maxCachedFonts: Int) {
    capacity = max(1, maxCachedFonts)
  }

  var count: Int { state.withLock { $0.entries.count } }
  var stats: (hits: UInt64, misses: UInt64) { state.withLock { ($0.hits, $0.misses) } }

  func resolve(_ key: HarfBuzzFontCacheKey, create: () -> sending Font?) -> Entry? {
    if let hit = state.withLock({ state -> Entry? in
      guard let font = state.entries.get(key) else { return nil }
      state.hits &+= 1
      return font
    }) {
      return hit
    }
    guard let font = create() else { return nil }
    let created = Entry(font)
    var evicted: Entry?
    let resolved = state.withLock { state -> Entry in
      if let existing = state.entries.get(key) {
        state.hits &+= 1
        return existing
      }
      state.misses &+= 1
      state.entries.insert(created, forKey: key, maxEntries: capacity) { _, font in
        evicted = font
      }
      return created
    }
    withExtendedLifetime((created, evicted)) {}
    return resolved
  }
}

extension HarfBuzzLoader {
  /// Deterministic 64-bit FNV-1a hash of variable-font `(tag, value)` pairs used in font cache
  /// keys so distinct weights and optical sizes always resolve distinct `hb_font_t` handles.
  package static func variationHash(_ variations: [(tag: UInt32, value: Float)]) -> UInt64 {
    guard !variations.isEmpty else { return 0 }
    let sorted = variations.sorted { $0.tag < $1.tag }
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    let prime: UInt64 = 0x0000_0100_0000_01B3
    for item in sorted {
      let normalized = item.value.isFinite ? (item.value == 0.0 ? 0.0 : item.value) : 0.0
      let bits = normalized.bitPattern
      for shift in stride(from: 24, through: 0, by: -8) {
        hash = (hash ^ UInt64((item.tag >> shift) & 0xFF)) &* prime
      }
      for shift in stride(from: 24, through: 0, by: -8) {
        hash = (hash ^ UInt64((bits >> shift) & 0xFF)) &* prime
      }
    }
    return hash == 0 ? 1 : hash
  }

  internal static func makeCacheKey(
    fontSpan: Span<UInt8>,
    faceIndex: UInt32,
    cacheKey: UInt64?,
    variations: [(tag: UInt32, value: Float)]
  ) -> HarfBuzzFontCacheKey {
    let varHash = variationHash(variations)
    if let cacheKey {
      return .explicit(
        id: cacheKey,
        byteCount: fontSpan.count,
        faceIndex: faceIndex,
        variationsHash: varHash
      )
    }
    return fingerprint(fontSpan, faceIndex: faceIndex, variationsHash: varHash)
  }

  private static func fingerprint(
    _ bytes: Span<UInt8>,
    faceIndex: UInt32,
    variationsHash: UInt64
  ) -> HarfBuzzFontCacheKey {
    var lo: UInt64 = 0xCBF2_9CE4_8422_2325
    var hi: UInt64 = 0x9E37_79B9_7F4A_7C15
    let raw = RawSpan(elements: bytes)
    var offset = 0
    while bytes.count - offset >= 8 {
      let word = unsafe raw.unsafeLoadUnaligned(fromByteOffset: offset, as: UInt64.self)
      lo = (lo ^ word) &* 0x0000_0100_0000_01B3
      hi = (hi ^ (word &+ UInt64(offset))) &* 0xBF58_476D_1CE4_E5B9
      offset += 8
    }
    while offset < bytes.count {
      let b = UInt64(bytes[offset])
      lo = (lo ^ b) &* 0x0000_0100_0000_01B3
      hi = (hi ^ (b << 5)) &* 0xBF58_476D_1CE4_E5B9
      offset += 1
    }
    return .contentHash(
      hashLo: lo,
      hashHi: hi,
      byteCount: bytes.count,
      faceIndex: faceIndex,
      variationsHash: variationsHash
    )
  }
}
