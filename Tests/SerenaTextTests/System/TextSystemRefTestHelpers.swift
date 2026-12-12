import SerenaRef
import SerenaText

extension TextSystem {
  /// Installs current R8 glyph pages and Windfoil outline store onto a `SerenaRefBackend`.
  func installResources(into backend: inout SerenaRefBackend) {
    backend.glyphPages = atlas.glyphPages()
    backend.outlineStore = outlineStore
  }
}
