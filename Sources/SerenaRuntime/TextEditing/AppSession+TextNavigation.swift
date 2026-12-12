package import SerenaCore
package import SerenaText

package struct TextNavigationConstraints: Equatable {
  let width: Float
  let style: TextStyle
  let spans: [TextSpan]
  let fontGeneration: UInt64
  let policy: FontResolutionPolicy
  let catalogID: ObjectIdentifier
  let locale: String?
}

extension AppSession {
  /// Selection-only commits reuse glyph geometry. A font, width, or style change must reflow it.
  package func navigationConstraints(for id: NodeID) -> TextNavigationConstraints? {
    guard let spec = textEmitter.retainedTextSpec(for: id, layoutIDByNodeID: layoutIDByNodeID)
    else { return nil }
    let width = textEmitter.textWrapWidth(
      for: id, layoutIDByNodeID: layoutIDByNodeID,
      layoutStore: layoutStore, lastLayoutRect: lastLayoutRect(for: id)
    )
    return TextNavigationConstraints(
      width: width, style: spec.style, spans: spec.spans,
      fontGeneration: textEmitter.textSystem.registryGeneration, policy: fontResolutionPolicy,
      catalogID: ObjectIdentifier(systemFontCatalog), locale: preferredLocale
    )
  }

  /// Use the committed leaf's typography and content box. Keyboard events may arrive between
  /// commits, so the document being navigated can already differ from the displayed text.
  package func textLayout(
    for nodeID: NodeID, editing text: String? = nil, spans: [TextSpan] = []
  ) -> TextLayout? {
    textEmitter.resolvedTextLayout(
      for: nodeID, layoutIDByNodeID: layoutIDByNodeID, layoutStore: layoutStore,
      lastLayoutRect: lastLayoutRect(for: nodeID), editing: text, spans: spans
    )?.layout
  }
}
