internal import SerenaA11y
package import SerenaCore
internal import SerenaHostSPI
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - Searchable Modifier & Token Chips

/// Marker protocol for identifiable, sendable search token values rendered as inline chips by
/// `.searchable(text:tokens:prompt:token:)`.
public protocol SearchTokenIdentifiable: Identifiable, Sendable {}

internal struct SearchTokenChipItem {
  let id: String
  let view: AnyView
  let onRemove: @AppActor () -> Void
}

internal struct SearchTokenProvider {
  let chips: @AppActor () -> [SearchTokenChipItem]
  let removeLast: @AppActor () -> Void
  let clearAll: @AppActor () -> Void
}

internal struct SearchFieldChromeView: View {
  let text: Binding<String>
  let tokenProvider: SearchTokenProvider?
  let prompt: String
  let isCompactBar: Bool
  let fieldID: String
  @Environment(\.theme) private var theme

  @AppActor
  var body: some View {
    let current = text.wrappedValue
    let binding = text
    let chips = tokenProvider?.chips() ?? []
    let provider = tokenProvider
    let hasClearableContent = !current.isEmpty || !chips.isEmpty
    let row = HStack(alignment: .center, spacing: 6) {
      Image(systemName: "search", size: 14)
        .foregroundStyle(theme.palette.foregroundMuted)
        .flexShrink(0)
      ForEach(Array(chips.enumerated()), id: \.element.id) { pair in
        tokenChipView(pair.element)
      }
      TextField(prompt, text: text)
        .textFieldStyle(.plain)
        .submitLabel(.search)
        .accessibilityAddTraits(.isSearchField)
        .accessibilityLabel(prompt)
        .frame(minWidth: chips.isEmpty ? 100 : 72, minHeight: 24)
        .flexGrow(1)
        .flexShrink(1)
        .onKeyDown { key in
          guard key.code == .backspace && binding.wrappedValue.isEmpty, let provider else {
            return false
          }
          guard !provider.chips().isEmpty else { return false }
          provider.removeLast()
          return true
        }
        .id(fieldID)
      if hasClearableContent {
        HStack(alignment: .center, spacing: 0) {
          Image(systemName: "x", size: 12)
            .foregroundStyle(theme.palette.foregroundMuted)
        }
        .padding(4)
        .cornerRadius(theme.radii.sm)
        .controlSemantics(
          role: .button,
          label: "Clear search",
          focusable: true,
          onPress: {
            binding.wrappedValue = ""
            provider?.clearAll()
          }
        )
        .id("\(fieldID).clear")
      }
    }
    .padding(horizontal: 8, vertical: 4)
    .background(theme.palette.surfaceSubtle)
    .border(theme.palette.border, width: 1)
    .cornerRadius(theme.radii.md)

    if isCompactBar {
      let compactWidth: Float =
        chips.isEmpty ? 190 : min(190 + Float(chips.count) * 76, 360)
      row.frame(width: .points(compactWidth), minHeight: .points(30)).flexShrink(0)
    } else {
      row.frame(minHeight: 32).fillCrossAxis()
    }
  }

  @AppActor
  private func tokenChipView(_ chip: SearchTokenChipItem) -> some View {
    HStack(alignment: .center, spacing: 4) {
      chip.view
        .font(theme.typography.caption)
        .foregroundStyle(theme.palette.accent)
      HStack(alignment: .center, spacing: 0) {
        Image(systemName: "x", size: 10)
          .foregroundStyle(theme.palette.accent)
      }
      .padding(2)
      .cornerRadius(theme.radii.sm)
      .controlSemantics(
        role: .button,
        label: "Remove token",
        focusable: true,
        onPress: chip.onRemove
      )
      .id("\(fieldID).token.\(chip.id).remove")
    }
    .padding(horizontal: 6, vertical: 2)
    .background(theme.palette.accentSubtle)
    .border(theme.palette.accent.scaledOpacity(by: 0.35), width: 1)
    .cornerRadius(theme.radii.pill)
    .flexShrink(0)
    .id("\(fieldID).token.\(chip.id)")
  }
}

/// Modifier publishing `NavigationBarSearchSlot` inside `NavigationStack` or rendering an inline
/// search bar header directly above standalone containers.
package struct SearchableModifierView<Base: View>: PrimitiveView, ViewLowerable {
  package let base: Base
  package let text: Binding<String>
  internal let tokenProvider: SearchTokenProvider?
  package let prompt: String
  package let provenance: SourceProvenance

  internal init(
    base: Base,
    text: Binding<String>,
    tokenProvider: SearchTokenProvider? = nil,
    prompt: String,
    fileID: StaticString,
    line: UInt,
    column: UInt
  ) {
    self.base = base
    self.text = text
    self.tokenProvider = tokenProvider
    self.prompt = prompt
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let inNavStack = session.environment.navigationStackContext != nil
    let searchBinding = text
    let searchTokens = tokenProvider
    let searchPrompt = prompt
    if inNavStack {
      let (baseNodes, captured) = session.capturePreferences { s in
        s.lowerView(base, path: path, overlayPatch: overlayPatch)
      }
      let anchorKey = PresentationPortalHelpers.anchorKey(
        for: baseNodes,
        overlayPatch: overlayPatch
      )
      let fieldID = anchorKey.map { "\($0).search" } ?? "searchable.field"
      let capturedEnv = session.environment
      let capturedLayer = session.environmentLayer
      let slot = NavigationBarSearchSlot(id: fieldID) {
        AnyView(
          CapturedEnvironmentView(
            environment: capturedEnv,
            layer: capturedLayer,
            content: SearchFieldChromeView(
              text: searchBinding,
              tokenProvider: searchTokens,
              prompt: searchPrompt,
              isCompactBar: true,
              fieldID: fieldID
            )
          )
        )
      }
      var updated = captured
      updated.replace(NavigationBarSearchPreferenceKey.self, value: slot)
      session.collectedPreferences.merge(updated)
      return baseNodes
    }

    return lowerStandaloneSearchHeader(
      searchBinding: searchBinding,
      tokenProvider: searchTokens,
      searchPrompt: searchPrompt,
      path: path,
      overlayPatch: overlayPatch,
      in: &session
    )
  }

  @AppActor
  private func lowerStandaloneSearchHeader(
    searchBinding: Binding<String>,
    tokenProvider: SearchTokenProvider?,
    searchPrompt: String,
    path: StructuralPath,
    overlayPatch: StylePatch?,
    in session: inout LoweringSession
  ) -> [LoweredNode] {
    var outerPatch = StylePatch(role: .group)
    outerPatch.layout.display = .flex
    outerPatch.layout.direction = .column
    outerPatch.layout.alignItems = .stretch
    if let overlayPatch {
      outerPatch.formMerge(with: overlayPatch)
    }
    let nodePath = session.resolvePath(path, key: outerPatch.id)
    var baseNodes = session.withContainerDepth { s in
      s.withParentStackAxis(.vertical) { inner in
        inner.lowerView(base, path: nodePath.child(tag: 0x58, value: 0), overlayPatch: nil)
      }
    }
    ChromeLayoutHelpers.liftVerticalBounds(from: &baseNodes, into: &outerPatch)
    let anchorKey = PresentationPortalHelpers.anchorKey(for: baseNodes, overlayPatch: overlayPatch)
    let fieldID = anchorKey.map { "\($0).search" } ?? "searchable.field"
    let theme = session.environment.theme
    let headerView = VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: theme.spacing.sm) {
        SearchFieldChromeView(
          text: searchBinding,
          tokenProvider: tokenProvider,
          prompt: searchPrompt,
          isCompactBar: false,
          fieldID: fieldID
        )
      }
      .padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xs)
      .background(theme.palette.surface)
      .fillCrossAxis()
      Divider()
    }
    .fillCrossAxis()
    .flexShrink(0)
    let headerNodes = session.withContainerDepth { s in
      s.withParentStackAxis(.vertical) { inner in
        inner.lowerView(headerView, path: nodePath.child(tag: 0x58, value: 1), overlayPatch: nil)
      }
    }
    let bodyNodes = ChromeLayoutHelpers.wrapVerticalBodyIfNeeded(
      baseNodes,
      outerHeight: outerPatch.layout.height,
      path: nodePath.child(tag: 0x58, value: 2),
      provenance: provenance,
      in: session
    )
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: outerPatch,
        provenance: provenance,
        children: headerNodes + bodyNodes
      )
    ]
  }
}

// MARK: - Toolbar Placement, Items, Spacer, & Builder

/// Semantic placement slot for `ToolbarItem` and `ToolbarSpacer` inside `.toolbar { ... }`.
@frozen
public enum ToolbarItemPlacement:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable
{
  case automatic = 0
  case primaryAction = 1
  case cancellationAction = 2
  case confirmationAction = 3
  case navigation = 4
  case principal = 5
  case status = 6
  case bottomBar = 7
  case destructiveAction = 8

  internal var navigationBarPlacement: NavigationBarToolbarItem.Placement {
    switch self {
    case .automatic: .automatic
    case .primaryAction: .primaryAction
    case .cancellationAction: .cancellationAction
    case .confirmationAction: .confirmationAction
    case .navigation: .navigation
    case .principal: .principal
    case .status: .status
    case .bottomBar: .automatic
    case .destructiveAction: .destructiveAction
    }
  }
}

/// Type-erased toolbar element produced by `ToolbarContentBuilder`.
public struct AnyToolbarEntry {
  public let id: String?
  public let placement: ToolbarItemPlacement
  internal let isSpacer: Bool
  internal let view: AnyView
}

/// Protocol adopted by declarative toolbar elements (`ToolbarItem`, `ToolbarSpacer`).
public protocol ToolbarContent: SendableMetatype {
  var toolbarEntries: [AnyToolbarEntry] { get }
}

/// Declarative item placed into an enclosing `NavigationStack` bar or standalone toolbar strip.
public struct ToolbarItem<Content: View>: ToolbarContent {
  public let id: String?
  public let placement: ToolbarItemPlacement
  public let content: Content

  public init(
    id: String? = nil,
    placement: ToolbarItemPlacement = .automatic,
    @ViewBuilder content: () -> Content
  ) {
    self.id = id
    self.placement = placement
    self.content = content()
  }

  public var toolbarEntries: [AnyToolbarEntry] {
    [AnyToolbarEntry(id: id, placement: placement, isSpacer: false, view: AnyView(content))]
  }
}

/// Flexible or fixed spacer separating groups of items inside `.toolbar { ... }`.
public struct ToolbarSpacer: ToolbarContent, Sendable, Equatable, Hashable {
  @frozen
  public enum Sizing: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
    case flexible = 0
    case fixed = 1
  }

  public let sizing: Sizing
  public let placement: ToolbarItemPlacement

  public init(_ sizing: Sizing = .flexible, placement: ToolbarItemPlacement = .automatic) {
    self.sizing = sizing
    self.placement = placement
  }

  public var toolbarEntries: [AnyToolbarEntry] {
    let spacerView: AnyView =
      sizing == .fixed
      ? AnyView(Box().frame(width: 12, height: 1).flexShrink(0))
      : AnyView(Spacer(minLength: 8))
    return [AnyToolbarEntry(id: nil, placement: placement, isSpacer: true, view: spacerView)]
  }
}

/// Result builder composing single, tuple, optional, conditional, and loop toolbar elements.
@resultBuilder
public enum ToolbarContentBuilder {
  public static func buildExpression<C: ToolbarContent>(_ content: C) -> [AnyToolbarEntry] {
    content.toolbarEntries
  }

  public static func buildExpression<V: View>(_ view: V) -> [AnyToolbarEntry] {
    [AnyToolbarEntry(id: nil, placement: .automatic, isSpacer: false, view: AnyView(view))]
  }

  public static func buildBlock() -> [AnyToolbarEntry] {
    []
  }

  public static func buildBlock(_ components: [AnyToolbarEntry]...) -> [AnyToolbarEntry] {
    var result: [AnyToolbarEntry] = []
    for part in components {
      result.append(contentsOf: part)
    }
    return result
  }

  public static func buildOptional(_ component: [AnyToolbarEntry]?) -> [AnyToolbarEntry] {
    component ?? []
  }

  public static func buildEither(first component: [AnyToolbarEntry]) -> [AnyToolbarEntry] {
    component
  }

  public static func buildEither(second component: [AnyToolbarEntry]) -> [AnyToolbarEntry] {
    component
  }

  public static func buildArray(_ components: [[AnyToolbarEntry]]) -> [AnyToolbarEntry] {
    var result: [AnyToolbarEntry] = []
    for part in components {
      result.append(contentsOf: part)
    }
    return result
  }

  public static func buildLimitedAvailability(_ component: [AnyToolbarEntry]) -> [AnyToolbarEntry] {
    component
  }
}

// MARK: - View Extensions (.searchable, .toolbar)

extension View {
  /// Adds a declarative search field bound to `text` that publishes into an enclosing
  /// `NavigationStack` bar or renders an inline search header above standalone views.
  public func searchable(
    text: Binding<String>,
    prompt: String = "Search",
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    SearchableModifierView(
      base: self,
      text: text,
      tokenProvider: nil,
      prompt: prompt,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  /// Adds a declarative search field bound to `text` and inline removable `tokens` chips rendered
  /// via `token`, working inside both `NavigationStack` and standalone containers.
  public func searchable<Token: Identifiable & Sendable, TokenView: View>(
    text: Binding<String>,
    tokens: Binding<[Token]>,
    prompt: String = "Search",
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder token: @escaping @AppActor (Token) -> TokenView
  ) -> some View {
    let provider = SearchTokenProvider(
      chips: {
        tokens.wrappedValue.map { item in
          let itemID = item.id
          return SearchTokenChipItem(
            id: String(describing: itemID),
            view: AnyView(token(item)),
            onRemove: {
              tokens.wrappedValue.removeAll { $0.id == itemID }
            }
          )
        }
      },
      removeLast: {
        guard !tokens.wrappedValue.isEmpty else { return }
        tokens.wrappedValue.removeLast()
      },
      clearAll: {
        guard !tokens.wrappedValue.isEmpty else { return }
        tokens.wrappedValue.removeAll()
      }
    )
    return SearchableModifierView(
      base: self,
      text: text,
      tokenProvider: provider,
      prompt: prompt,
      fileID: fileID,
      line: line,
      column: column
    )
  }

  /// Attaches declarative toolbar items and spacers that publish into an enclosing
  /// `NavigationStack` bar or render standalone top/bottom toolbar strips.
  public func toolbar(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ToolbarContentBuilder content: () -> [AnyToolbarEntry]
  ) -> some View {
    ToolbarModifierView(
      base: self,
      entries: content(),
      fileID: fileID,
      line: line,
      column: column
    )
  }
}
