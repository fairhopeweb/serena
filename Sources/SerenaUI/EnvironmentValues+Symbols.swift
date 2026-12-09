internal import SerenaCore
internal import SerenaRuntime

/// Grouped symbol and multi-style foreground state stored inline in `EnvironmentValues.Storage`.
internal struct SymbolEnvironmentState: Sendable, Equatable {
  var secondaryForegroundStyle: AnyShapeStyle?
  var tertiaryForegroundStyle: AnyShapeStyle?
  var imageScale: ImageScale = .medium
  var symbolRenderingMode: SymbolRenderingMode?
  var symbolVariant: SymbolVariant = .none
  var symbolCatalog: SymbolCatalog = .default
}

// MARK: - Symbol & Multi-Style Foreground Environment Properties

extension EnvironmentValues {
  /// Secondary foreground `ShapeStyle` used by `.palette` vector symbols.
  public var secondaryForegroundStyle: AnyShapeStyle? {
    get {
      Self.activeRecorder?.record(.secondaryForegroundStyle) {
        .secondaryForegroundStyle(SendableBox(storage.symbols.secondaryForegroundStyle))
      }
      return storage.symbols.secondaryForegroundStyle
    }
    set {
      Self.activeWriteTracker?.record(.secondaryForegroundStyle)
      guard storage.symbols.secondaryForegroundStyle != newValue else { return }
      ensureUnique().symbols.secondaryForegroundStyle = newValue
    }
  }

  /// Tertiary foreground `ShapeStyle` used by `.palette` vector symbols.
  public var tertiaryForegroundStyle: AnyShapeStyle? {
    get {
      Self.activeRecorder?.record(.tertiaryForegroundStyle) {
        .tertiaryForegroundStyle(SendableBox(storage.symbols.tertiaryForegroundStyle))
      }
      return storage.symbols.tertiaryForegroundStyle
    }
    set {
      Self.activeWriteTracker?.record(.tertiaryForegroundStyle)
      guard storage.symbols.tertiaryForegroundStyle != newValue else { return }
      ensureUnique().symbols.tertiaryForegroundStyle = newValue
    }
  }

  /// Semantic scale tier (`.small`, `.medium`, `.large`) applied to descendant vector symbols.
  public var imageScale: ImageScale {
    get {
      Self.activeRecorder?.record(.imageScale) { .imageScale(storage.symbols.imageScale) }
      return storage.symbols.imageScale
    }
    set {
      Self.activeWriteTracker?.record(.imageScale)
      guard storage.symbols.imageScale != newValue else { return }
      ensureUnique().symbols.imageScale = newValue
    }
  }

  /// Active rendering mode (`.monochrome`, `.hierarchical`, `.palette`, `.multicolor`, or `nil`
  /// for automatic selection) applied to descendant vector symbols.
  public var symbolRenderingMode: SymbolRenderingMode? {
    get {
      Self.activeRecorder?.record(.symbolRenderingMode) {
        .symbolRenderingMode(storage.symbols.symbolRenderingMode)
      }
      return storage.symbols.symbolRenderingMode
    }
    set {
      Self.activeWriteTracker?.record(.symbolRenderingMode)
      guard storage.symbols.symbolRenderingMode != newValue else { return }
      ensureUnique().symbols.symbolRenderingMode = newValue
    }
  }

  /// Active SF-Symbols-compatible variant set applied to descendant vector symbols.
  public var symbolVariant: SymbolVariant {
    get {
      Self.activeRecorder?.record(.symbolVariant) {
        .symbolVariant(storage.symbols.symbolVariant)
      }
      return storage.symbols.symbolVariant
    }
    set {
      Self.activeWriteTracker?.record(.symbolVariant)
      guard storage.symbols.symbolVariant != newValue else { return }
      ensureUnique().symbols.symbolVariant = newValue
    }
  }

  /// Active ordered stack of `SymbolPack`s used to resolve `Image(systemName:)`.
  public var symbolCatalog: SymbolCatalog {
    get {
      Self.activeRecorder?.record(.symbolCatalog) {
        .symbolCatalog(storage.symbols.symbolCatalog)
      }
      return storage.symbols.symbolCatalog
    }
    set {
      Self.activeWriteTracker?.record(.symbolCatalog)
      guard storage.symbols.symbolCatalog != newValue else { return }
      ensureUnique().symbols.symbolCatalog = newValue
    }
  }

  internal var rawSecondaryForegroundStyle: AnyShapeStyle? {
    storage.symbols.secondaryForegroundStyle
  }
  internal var rawTertiaryForegroundStyle: AnyShapeStyle? {
    storage.symbols.tertiaryForegroundStyle
  }
  internal var rawImageScale: ImageScale { storage.symbols.imageScale }
  internal var rawSymbolRenderingMode: SymbolRenderingMode? { storage.symbols.symbolRenderingMode }
  internal var rawSymbolVariant: SymbolVariant { storage.symbols.symbolVariant }
  internal var rawSymbolCatalog: SymbolCatalog { storage.symbols.symbolCatalog }
}

// MARK: - Scoping Primitive for Derived Symbol Environment Transforms

internal struct SymbolEnvironmentTransformView<Content: View>: PrimitiveView, ViewLowerable {
  internal let shadowedKeys: [EnvironmentKeyID]
  internal let transform: @Sendable (inout EnvironmentValues) -> Void
  internal let provenance: SourceProvenance
  internal let content: Content

  internal init(
    shadowedKeys: [EnvironmentKeyID],
    content: Content,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    transform: @escaping @Sendable (inout EnvironmentValues) -> Void
  ) {
    self.shadowedKeys = shadowedKeys
    self.transform = transform
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let previousLayer = session.environmentLayer
    let wrappedOverlay = overlayPatch.map {
      session.wrapStylePatchCallbacks($0, with: previousLayer)
    }
    var scopedEnv = session.environment
    transform(&scopedEnv)
    let capturedTransform = transform
    let childPath = path.child(tag: 0x0C, value: 3)
    return session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: shadowedKeys,
      apply: { capturedTransform(&$0) },
      body: { $0.lowerView(content, path: childPath, overlayPatch: wrappedOverlay) }
    )
  }
}

// MARK: - View Modifiers

extension View {
  /// Sets primary and secondary foreground `ShapeStyle` values for descendant `.palette` symbols
  /// and text (inner-wins precedence, clearing any inherited tertiary override).
  public func foregroundStyle<S1: ShapeStyle, S2: ShapeStyle>(
    _ primary: S1,
    _ secondary: S2
  ) -> some View {
    let wrappedPrimary = AnyShapeStyle(primary)
    let wrappedSecondary = AnyShapeStyle(secondary)
    return updatingInheritedForegroundStyle { patch in
      patch.foregroundStyle = wrappedPrimary
      patch.secondaryForegroundStyle = wrappedSecondary
      patch.tertiaryForegroundStyle = nil
      patch.assigned.formUnion([
        .foregroundStyle, .secondaryForegroundStyle, .tertiaryForegroundStyle,
      ])
    }
  }

  /// Sets primary, secondary, and tertiary foreground `ShapeStyle` values for descendant
  /// `.palette` symbols and text (inner-wins precedence).
  public func foregroundStyle<S1: ShapeStyle, S2: ShapeStyle, S3: ShapeStyle>(
    _ primary: S1,
    _ secondary: S2,
    _ tertiary: S3
  ) -> some View {
    let wrappedPrimary = AnyShapeStyle(primary)
    let wrappedSecondary = AnyShapeStyle(secondary)
    let wrappedTertiary = AnyShapeStyle(tertiary)
    return updatingInheritedForegroundStyle { patch in
      patch.foregroundStyle = wrappedPrimary
      patch.secondaryForegroundStyle = wrappedSecondary
      patch.tertiaryForegroundStyle = wrappedTertiary
      patch.assigned.formUnion([
        .foregroundStyle, .secondaryForegroundStyle, .tertiaryForegroundStyle,
      ])
    }
  }

  internal func updatingInheritedForegroundStyle(
    _ mutate: (inout StylePatch) -> Void
  ) -> StyledView {
    if let existing = self as? StyledView,
      existing.stylePatch.assigned.contains(.foregroundStyle)
    {
      return existing
    }
    return updatingStyle(mutate)
  }

  /// Sets the semantic `ImageScale` (`.small`, `.medium`, `.large`) for descendant vector symbols.
  public func imageScale(
    _ scale: ImageScale,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.imageScale, scale, fileID: fileID, line: line, column: column)
  }

  /// Sets the `SymbolRenderingMode` for descendant vector symbols.
  public func symbolRenderingMode(
    _ mode: SymbolRenderingMode?,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.symbolRenderingMode, mode, fileID: fileID, line: line, column: column)
  }

  /// Combines `variant` into the active `SymbolVariant` for descendant vector symbols (passing
  /// `.none` clears inherited variants; setting an enclosure replaces any prior enclosure).
  public func symbolVariant(
    _ variant: SymbolVariant,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    SymbolEnvironmentTransformView(
      shadowedKeys: variant == .none ? [.symbolVariant] : [],
      content: self,
      fileID: fileID,
      line: line,
      column: column
    ) { env in
      if variant == .none {
        env.symbolVariant = .none
      } else {
        var next = env.symbolVariant
        if !variant.intersection(.enclosureMask).isEmpty {
          next.subtract(.enclosureMask)
        }
        next.formUnion(variant)
        env.symbolVariant = next
      }
    }
  }

  /// Replaces the active `SymbolCatalog` for descendant `Image(systemName:)` views.
  public func symbolCatalog(
    _ catalog: SymbolCatalog,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.symbolCatalog, catalog, fileID: fileID, line: line, column: column)
  }

  /// Prepends a custom `SymbolPack` ahead of the active `SymbolCatalog` so custom symbols extend
  /// and override built-in icons cleanly within this subtree.
  public func symbolPack(
    _ pack: any SymbolPack,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    SymbolEnvironmentTransformView(
      shadowedKeys: [],
      content: self,
      fileID: fileID,
      line: line,
      column: column
    ) { env in
      env.symbolCatalog = env.symbolCatalog.prepending(pack)
    }
  }
}
