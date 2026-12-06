internal import CSerenaFonts
import Synchronization

/// Isolated `@safe` reader copying embedded C23 `#embed` font bytes out of `CSerenaFonts`.
@safe
private enum EmbeddedFontBlobReader {
  enum FontKind: Sendable {
    case interRegular
    case interBold
    case jetBrainsMonoRegular
    case jetBrainsMonoBold
  }

  static func copyBytes(for kind: FontKind) -> [UInt8] {
    let blob: SerenaEmbeddedFontBlob =
      switch kind {
      case .interRegular: unsafe serena_font_inter_regular()
      case .interBold: unsafe serena_font_inter_bold()
      case .jetBrainsMonoRegular: unsafe serena_font_jetbrains_mono_regular()
      case .jetBrainsMonoBold: unsafe serena_font_jetbrains_mono_bold()
      }
    let length = unsafe blob.length
    guard let ptr = unsafe blob.bytes, length > 0 else { return [] }
    let buffer = unsafe UnsafeBufferPointer<UInt8>(start: ptr, count: length)
    return unsafe Array(buffer)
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
/// Each `.ttf` binary is parsed once on first access and cached behind a `Synchronization.Mutex`
/// so constructing new `TextSystem` instances performs zero re-parsing and zero disk I/O.
public enum BundledFonts {
  private static let cache = Mutex(BundledFontCacheState())

  /// Bundled `Inter` Regular (`FontWeight.regular`, 2048 upem).
  public static var interRegular: SFNTFontFace {
    loadCached(
      kind: .interRegular,
      get: { $0.interRegular },
      set: { $0.interRegular = $1 }
    )
  }

  /// Bundled `Inter` Bold (`FontWeight.bold`, 2048 upem).
  public static var interBold: SFNTFontFace {
    loadCached(
      kind: .interBold,
      get: { $0.interBold },
      set: { $0.interBold = $1 }
    )
  }

  /// Bundled `JetBrains Mono` Regular (`FontWeight.regular`, 1000 upem, monospace).
  public static var jetBrainsMonoRegular: SFNTFontFace {
    loadCached(
      kind: .jetBrainsMonoRegular,
      get: { $0.jetBrainsMonoRegular },
      set: { $0.jetBrainsMonoRegular = $1 }
    )
  }

  /// Bundled `JetBrains Mono` Bold (`FontWeight.bold`, 1000 upem, monospace).
  public static var jetBrainsMonoBold: SFNTFontFace {
    loadCached(
      kind: .jetBrainsMonoBold,
      get: { $0.jetBrainsMonoBold },
      set: { $0.jetBrainsMonoBold = $1 }
    )
  }

  /// All four bundled production SFNT font faces in registration order.
  public static var allFaces: [SFNTFontFace] {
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
    let bytes = EmbeddedFontBlobReader.copyBytes(for: kind)
    let parsed: SFNTFontFace
    do {
      parsed = try SFNTParser.parse(bytes)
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
