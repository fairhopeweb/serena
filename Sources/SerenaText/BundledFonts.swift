internal import CSerenaFonts
import Synchronization

/// Isolated `@safe` reader exposing embedded C23 `#embed` font `rodata` directly as `Span<UInt8>`.
@safe
private enum EmbeddedFontBlobReader {
  enum FontKind: Sendable {
    case interRegular
    case interBold
    case jetBrainsMonoRegular
    case jetBrainsMonoBold
  }

  static func withFontSpan<R, E: Error>(
    for kind: FontKind,
    _ body: (Span<UInt8>) throws(E) -> R
  ) throws(E) -> R {
    guard let rodata = staticRodata(for: kind) else {
      let emptyBuffer = unsafe UnsafeBufferPointer<UInt8>(start: nil, count: 0)
      let empty = unsafe Span<UInt8>(_unsafeElements: emptyBuffer)
      return try body(empty)
    }
    return try rodata.withSpan(body)
  }

  static func staticRodata(for kind: FontKind) -> StaticFontBlob? {
    let blob: SerenaEmbeddedFontBlob =
      switch kind {
      case .interRegular: unsafe serena_font_inter_regular()
      case .interBold: unsafe serena_font_inter_bold()
      case .jetBrainsMonoRegular: unsafe serena_font_jetbrains_mono_regular()
      case .jetBrainsMonoBold: unsafe serena_font_jetbrains_mono_bold()
      }
    let length = unsafe blob.length
    guard let ptr = unsafe blob.bytes, length > 0 else { return nil }
    return unsafe StaticFontBlob(baseAddress: ptr, count: length)
  }
}

private struct BundledFontCacheState: Sendable {
  var interRegular: SFNTFontFace?
  var interBold: SFNTFontFace?
  var jetBrainsMonoRegular: SFNTFontFace?
  var jetBrainsMonoBold: SFNTFontFace?
}

/// Process-cached production TrueType fonts bundled with Serena (`Inter` v4.1 and
/// `JetBrains Mono` v2.304, Regular & Bold).
///
/// Each `.ttf` binary is parsed directly from static C23 `#embed` `rodata` via `Span<UInt8>` once
/// on first access and cached behind a `Synchronization.Mutex` with zero startup heap copies of
/// the raw `.ttf` blobs and zero disk I/O.
package enum BundledFonts {
  private static let cache = Mutex(BundledFontCacheState())

  /// Bundled `Inter` Regular (`FontWeight.regular`, 2048 upem).
  package static var interRegular: SFNTFontFace {
    loadCached(
      kind: .interRegular,
      get: { $0.interRegular },
      set: { $0.interRegular = $1 }
    )
  }

  /// Bundled `Inter` Bold (`FontWeight.bold`, 2048 upem).
  package static var interBold: SFNTFontFace {
    loadCached(
      kind: .interBold,
      get: { $0.interBold },
      set: { $0.interBold = $1 }
    )
  }

  /// Bundled `JetBrains Mono` Regular (`FontWeight.regular`, 1000 upem, monospace).
  package static var jetBrainsMonoRegular: SFNTFontFace {
    loadCached(
      kind: .jetBrainsMonoRegular,
      get: { $0.jetBrainsMonoRegular },
      set: { $0.jetBrainsMonoRegular = $1 }
    )
  }

  /// Bundled `JetBrains Mono` Bold (`FontWeight.bold`, 1000 upem, monospace).
  package static var jetBrainsMonoBold: SFNTFontFace {
    loadCached(
      kind: .jetBrainsMonoBold,
      get: { $0.jetBrainsMonoBold },
      set: { $0.jetBrainsMonoBold = $1 }
    )
  }

  /// All four bundled production SFNT font faces in registration order.
  package static var allFaces: [SFNTFontFace] {
    [interRegular, interBold, jetBrainsMonoRegular, jetBrainsMonoBold]
  }

  private static func loadCached(
    kind: EmbeddedFontBlobReader.FontKind,
    get: (BundledFontCacheState) -> SFNTFontFace?,
    set: (inout BundledFontCacheState, SFNTFontFace) -> Void
  ) -> SFNTFontFace {
    if let existing = cache.withLock({ get($0) }) {
      return existing
    }
    let rodata = EmbeddedFontBlobReader.staticRodata(for: kind)
    let backing: RawFontBacking = rodata.map { .staticRodata($0) } ?? .none
    let parsed: SFNTFontFace
    do {
      parsed = try EmbeddedFontBlobReader.withFontSpan(for: kind) { span throws(SFNTError) in
        try SFNTParser.parseFace(span, index: 0, rawFontBacking: backing)
      }
    } catch {
      preconditionFailure("Bundled font '\(kind)' failed SFNT parsing: \(error)")
    }
    return cache.withLock { state in
      if let existing = get(state) {
        return existing
      }
      set(&state, parsed)
      return parsed
    }
  }
}
