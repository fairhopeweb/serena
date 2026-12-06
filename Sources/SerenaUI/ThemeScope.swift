public import SerenaCore
internal import SerenaRuntime

/// Environment scoping view that applies an explicit `Theme` to all descendant `SerenaUI` and
/// `SerenaKit` views during lowering and restores the enclosing environment afterward.
public struct ThemeScopeView<Content: View>: PrimitiveView, ViewLowerable {
  public let theme: Theme
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    theme: Theme,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.theme = theme
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let previousEnv = session.environment
    let scopedEnv = UIEnvironment(
      theme: theme,
      colorScheme: theme.colorScheme,
      reducedMotion: previousEnv.reducedMotion,
      viewportSize: previousEnv.viewportSize
    )
    session.environment = scopedEnv
    defer { session.environment = previousEnv }
    return scopedEnv.withActive {
      session.lowerView(
        content,
        path: path.child(tag: 0x0B, value: 1),
        overlayPatch: overlayPatch
      )
    }
  }
}

extension View {
  /// Overrides the active `Theme` and `ColorScheme` for all descendant `SerenaUI` and `SerenaKit`
  /// views while restoring the enclosing environment cleanly after lowering.
  public func preferredTheme(
    _ theme: Theme,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> ThemeScopeView<Self> {
    ThemeScopeView(theme: theme, fileID: fileID, line: line, column: column) {
      self
    }
  }
}
