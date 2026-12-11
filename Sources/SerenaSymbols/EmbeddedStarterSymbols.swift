private import CSerenaSymbols

/// Safe leaf exposing the C23 `#embed`-compiled Lucide starter symbol table as a zero-copy
/// `Span<UInt8>` so `SerenaUI` stays 100% free of `unsafe` pointer code.
@safe
package enum EmbeddedStarterSymbols {
  package static func withBytes<R, E: Error>(_ body: (Span<UInt8>) throws(E) -> R) throws(E) -> R {
    let blob = unsafe serena_starter_symbols_blob()
    let length = unsafe blob.length
    guard let base = unsafe blob.bytes, length > 0 else {
      let empty: [UInt8] = []
      return try body(empty.span)
    }
    let buffer = unsafe UnsafeBufferPointer<UInt8>(start: base, count: Int(length))
    return try body(unsafe buffer.span)
  }
}
