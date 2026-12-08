private import SerenaA11y
private import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
private import SerenaText

/// Empty-state placeholder displaying an icon/title label, optional description, and optional
/// actions, plus standard `.search` / `.search(text:)` presets.
public struct ContentUnavailableView<Label: View, Description: View, Actions: View>: View {
  public let labelView: Label
  public let descriptionView: Description
  public let actionsView: Actions
  private let inferredTitle: String?
  @Environment(\.theme) private var theme

  public init(
    @ViewBuilder label: () -> Label,
    @ViewBuilder description: () -> Description = { EmptyView() },
    @ViewBuilder actions: () -> Actions = { EmptyView() }
  ) {
    let builtLabel = label()
    self.labelView = builtLabel
    self.descriptionView = description()
    self.actionsView = actions()
    self.inferredTitle = (builtLabel as? Text)?.content
  }

  public init(
    _ title: String,
    systemImage: String,
    description: Text? = nil
  )
  where
    Label == SerenaUI.Label<Text, Image>,
    Description == OptionalView<Text>,
    Actions == EmptyView
  {
    self.labelView = SerenaUI.Label(title, systemImage: systemImage)
    self.descriptionView = OptionalView(description)
    self.actionsView = EmptyView()
    self.inferredTitle = title
  }

  public init(
    _ title: String,
    icon: BuiltInIcon,
    description: Text? = nil
  )
  where
    Label == SerenaUI.Label<Text, Image>,
    Description == OptionalView<Text>,
    Actions == EmptyView
  {
    self.labelView = SerenaUI.Label(title, icon: icon)
    self.descriptionView = OptionalView(description)
    self.actionsView = EmptyView()
    self.inferredTitle = title
  }

  @AppActor
  public var body: some View {
    VStack(alignment: .center, spacing: theme.spacing.sm, justify: .center) {
      labelView
        .font(theme.typography.title)
        .fontWeight(.semiBold)
        .foregroundStyle(theme.palette.foreground)
      if Description.self != EmptyView.self {
        descriptionView
          .font(theme.typography.body)
          .foregroundStyle(theme.palette.foregroundMuted)
          .multilineTextAlignment(.center)
      }
      if Actions.self != EmptyView.self {
        HStack(alignment: .center, spacing: theme.spacing.sm) {
          actionsView
        }
        .padding(top: theme.spacing.xs, leading: 0, bottom: 0, trailing: 0)
      }
    }
    .padding(theme.spacing.xl)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .role(.group)
    .accessibilityLabel(inferredTitle ?? "Content Unavailable")
  }
}

extension ContentUnavailableView
where
  Label == SerenaUI.Label<Text, Image>,
  Description == OptionalView<Text>,
  Actions == EmptyView
{
  /// Standard empty search results placeholder.
  public static var search: Self {
    Self(
      "No Results",
      systemImage: "magnifyingglass",
      description: Text("Check the spelling or try a new search.")
    )
  }

  /// Standard empty search results placeholder interpolating the query `text`.
  public static func search(text: String) -> Self {
    let trimmed = text.trimmingASCIIWhitespace()
    let title = trimmed.isEmpty ? "No Results" : "No Results for \"\(trimmed)\""
    return Self(
      title,
      systemImage: "magnifyingglass",
      description: Text("Check the spelling or try a new search.")
    )
  }
}
