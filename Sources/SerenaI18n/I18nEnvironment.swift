private import SerenaLayout
public import SerenaUI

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

/// Composite view overriding only the active `LocaleID` (and optionally synchronizing
/// `layoutDirection`) while preserving any enclosing `MessageCatalog`.
private struct LocaleScopeView<Content: View>: View {
  let locale: LocaleID
  let syncLayoutDirection: Bool
  let fileID: StaticString
  let line: UInt
  let column: UInt
  let content: Content

  @Environment(\.i18n) private var current

  var body: some View {
    let base = content.environment(
      \.i18n,
      current.withLocale(locale),
      fileID: fileID,
      line: line,
      column: column
    )
    if syncLayoutDirection {
      base.environment(
        \.layoutDirection,
        locale.isRightToLeft ? .rightToLeft : .leftToRight,
        fileID: fileID,
        line: line,
        column: column
      )
    } else {
      base
    }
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
      column: column,
      content: self
    )
  }
}
