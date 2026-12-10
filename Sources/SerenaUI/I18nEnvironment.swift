public import SerenaCore
public import SerenaI18n
private import SerenaLayout
internal import SerenaRuntime

private struct I18nContextKey: EnvironmentKey {
  static let defaultValue = I18nContext.default
}

extension EnvironmentValues {
  /// Active localization context (`LocaleID` + `MessageCatalog`) read via `@Environment(\.i18n)`.
  public var i18n: I18nContext {
    get { self[I18nContextKey.self] }
    set { self[I18nContextKey.self] = newValue }
  }
}

/// Scoping primitive view overriding only the active `LocaleID` (and synchronizing
/// `layoutDirection`) while preserving any enclosing `MessageCatalog`.
package struct LocaleScopeView<Content: View>: PrimitiveView, ViewLowerable {
  package let locale: LocaleID
  package let syncLayoutDirection: Bool
  package let provenance: SourceProvenance
  package let content: Content

  package init(
    locale: LocaleID,
    syncLayoutDirection: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.locale = locale
    self.syncLayoutDirection = syncLayoutDirection
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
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
    let updatedContext = scopedEnv.i18n.withLocale(locale)
    var writtenKeys = scopedEnv.setTrackingKeys(\.i18n, to: updatedContext)
    let targetDirection: LayoutDirection = locale.isRightToLeft ? .rightToLeft : .leftToRight
    if syncLayoutDirection {
      writtenKeys.append(
        contentsOf: scopedEnv.setTrackingKeys(\.layoutDirection, to: targetDirection)
      )
    }
    let targetLocale = locale
    let shouldSync = syncLayoutDirection
    let childPath = path.child(tag: 0x0E, value: 1)
    return session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: writtenKeys,
      apply: { env in
        env.i18n = env.i18n.withLocale(targetLocale)
        if shouldSync {
          env.layoutDirection = targetDirection
        }
      },
      body: { $0.lowerView(content, path: childPath, overlayPatch: wrappedOverlay) }
    )
  }
}

extension View {
  /// Injects an `I18nContext` into the descendant view subtree and synchronizes `layoutDirection`
  /// with `context.isRightToLeft`.
  public func i18n(
    _ context: I18nContext,
    syncLayoutDirection: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    let base = environment(\.i18n, context, fileID: fileID, line: line, column: column)
    return Group {
      if syncLayoutDirection {
        base.environment(
          \.layoutDirection,
          context.isRightToLeft ? .rightToLeft : .leftToRight,
          fileID: fileID,
          line: line,
          column: column
        )
      } else {
        base
      }
    }
  }

  /// Overrides the active `LocaleID` for descendant views while preserving any ancestor
  /// `MessageCatalog`, and synchronizes `layoutDirection` when `syncLayoutDirection` is `true`.
  public func locale(
    _ locale: LocaleID,
    syncLayoutDirection: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    LocaleScopeView(
      locale: locale,
      syncLayoutDirection: syncLayoutDirection,
      fileID: fileID,
      line: line,
      column: column
    ) { self }
  }
}
