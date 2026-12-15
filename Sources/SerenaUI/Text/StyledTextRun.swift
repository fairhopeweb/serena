public import SerenaCore
public import SerenaLayout
internal import SerenaRuntime
public import SerenaText

/// Determines how read-only selection and copy traverse a styled run.
@frozen
public enum TextSelectionGranularity: UInt8, Sendable, Hashable, BitwiseCopyable {
  case character
  /// Selecting any portion includes the entire run, including text hidden by truncation.
  case atomic
  /// Excludes this range from highlights and the clipboard.
  case skip
}

/// A freshly captured closure must replace the previous action even if the text is unchanged.
internal final class InlineAction<Value: Sendable>: Sendable, Hashable {
  let value: Value
  init(_ value: Value) { self.value = value }
  static func == (lhs: InlineAction, rhs: InlineAction) -> Bool { lhs === rhs }
  func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// One segment of a rich paragraph. Include U+FFFC at the attachment's position in the string.
public struct StyledTextRun: Sendable, Hashable {
  public var text: String
  public var color: Color?
  public var fontSize: Float?
  public var weight: FontWeight?
  public var italic: Bool
  public var underline: Bool
  public var strikethrough: Bool
  public var letterSpacing: Float?
  public var link: String?
  public var fontFamily: String?
  public var fontFeatures: FontFeatureSet?
  public var layoutInsets: HorizontalInsets
  public var keepTogether: Bool
  public var maxInlineWidth: Float?
  public var truncationMode: TruncationMode
  public var attachment: InlineAttachmentMetrics?
  public var background: TextSpanDecoration?
  public var selectionGranularity: TextSelectionGranularity
  public var copyReplacement: String?
  public var attachmentImage: Image?
  public var linkID: String?
  internal var open: InlineAction<@AppActor (String) -> Void>?
  internal var hover: InlineAction<@AppActor (Bool, LayoutRect, Bool) -> Void>?
  internal var menu: InlineAction<@AppActor () -> AnyView>?

  /// Adjacent style fragments of one source link share an interaction range. App-defined
  /// actions, selection rules and hover paint retain their own exact span ranges.
  internal private(set) var linkGroup: Int?

  package mutating func inheritLink(_ destination: String, group: Int) {
    link = destination
    guard linkID == nil, open == nil, hover == nil, menu == nil, selectionGranularity == .character,
      copyReplacement == nil, attachment == nil, attachmentImage == nil,
      background?.hoverFill == nil, background?.hoverBorderColor == nil
    else { return }
    linkGroup = group
  }

  /// Receives the sanitized URL, or the app-defined link ID when no URL was supplied.
  public var onOpen: (@AppActor (String) -> Void)? {
    get { open?.value }
    set { open = newValue.map(InlineAction.init) }
  }

  /// Reports entry or exit, the visible fragment in window points and whether it was truncated.
  public var onHover: (@AppActor (Bool, LayoutRect, Bool) -> Void)? {
    get { hover?.value }
    set { hover = newValue.map(InlineAction.init) }
  }

  public init(
    _ text: String,
    color: Color? = nil,
    fontSize: Float? = nil,
    weight: FontWeight? = nil,
    italic: Bool = false,
    underline: Bool = false,
    strikethrough: Bool = false,
    letterSpacing: Float? = nil,
    link: String? = nil,
    fontFamily: String? = nil,
    fontFeatures: FontFeatureSet? = nil,
    layoutInsets: HorizontalInsets = .init(),
    keepTogether: Bool = false,
    maxInlineWidth: Float? = nil,
    truncationMode: TruncationMode = .tail,
    attachment: InlineAttachmentMetrics? = nil,
    background: TextSpanDecoration? = nil,
    selectionGranularity: TextSelectionGranularity = .character,
    copyReplacement: String? = nil,
    attachmentImage: Image? = nil,
    linkID: String? = nil,
    onOpen: (@AppActor (String) -> Void)? = nil,
    onHover: (@AppActor (Bool, LayoutRect, Bool) -> Void)? = nil
  ) {
    self.text = text
    self.color = color
    self.fontSize = fontSize.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
    self.weight = weight
    self.italic = italic
    self.underline = underline
    self.strikethrough = strikethrough
    self.letterSpacing = letterSpacing.flatMap { $0.isFinite ? $0 : nil }
    self.link = link
    self.fontFamily = fontFamily
    self.fontFeatures = fontFeatures
    self.layoutInsets = layoutInsets
    self.keepTogether = keepTogether
    self.maxInlineWidth = maxInlineWidth.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
    self.truncationMode = truncationMode
    self.attachment = attachment
    self.background = background
    self.selectionGranularity = selectionGranularity
    self.copyReplacement = copyReplacement
    self.attachmentImage = attachmentImage
    self.linkID = linkID
    self.onOpen = onOpen
    self.onHover = onHover
  }

  public init(
    text: String,
    color: Color? = nil,
    fontSize: Float? = nil,
    weight: FontWeight? = nil,
    italic: Bool = false,
    underline: Bool = false,
    strikethrough: Bool = false,
    letterSpacing: Float? = nil,
    link: String? = nil,
    fontFamily: String? = nil,
    fontFeatures: FontFeatureSet? = nil,
    layoutInsets: HorizontalInsets = .init(),
    keepTogether: Bool = false,
    maxInlineWidth: Float? = nil,
    truncationMode: TruncationMode = .tail,
    attachment: InlineAttachmentMetrics? = nil,
    background: TextSpanDecoration? = nil,
    selectionGranularity: TextSelectionGranularity = .character,
    copyReplacement: String? = nil,
    attachmentImage: Image? = nil,
    linkID: String? = nil,
    onOpen: (@AppActor (String) -> Void)? = nil,
    onHover: (@AppActor (Bool, LayoutRect, Bool) -> Void)? = nil
  ) {
    self.init(
      text, color: color,
      fontSize: fontSize,
      weight: weight,
      italic: italic,
      underline: underline,
      strikethrough: strikethrough,
      letterSpacing: letterSpacing,
      link: link,
      fontFamily: fontFamily,
      fontFeatures: fontFeatures,
      layoutInsets: layoutInsets,
      keepTogether: keepTogether,
      maxInlineWidth: maxInlineWidth,
      truncationMode: truncationMode,
      attachment: attachment,
      background: background,
      selectionGranularity: selectionGranularity,
      copyReplacement: copyReplacement,
      attachmentImage: attachmentImage,
      linkID: linkID,
      onOpen: onOpen,
      onHover: onHover)
  }

  /// Builds the menu only when this run receives a secondary click.
  public func contextMenu<Items: View>(
    @ViewBuilder _ items: @escaping @AppActor () -> Items
  ) -> StyledTextRun {
    var copy = self
    copy.menu = InlineAction { AnyView(items()) }
    return copy
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(text)
    hasher.combine(span(range: 0..<text.utf8.count))
    hasher.combine(link)
    hasher.combine(linkID)
    hasher.combine(linkGroup)
    hasher.combine(selectionGranularity)
    hasher.combine(copyReplacement)
    hasher.combine(open)
    hasher.combine(hover)
    hasher.combine(menu)
  }

  internal func span(range: Range<Int>) -> TextSpan {
    TextSpan(
      range: range, color: color,
      fontSize: fontSize.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
      weight: weight, style: italic ? .italic : nil, underline: underline ? true : nil,
      strikethrough: strikethrough ? true : nil,
      letterSpacing: letterSpacing.flatMap { $0.isFinite ? $0 : nil },
      fontFamily: fontFamily, fontFeatures: fontFeatures, layoutInsets: layoutInsets,
      keepTogether: keepTogether, maxInlineWidth: maxInlineWidth, truncationMode: truncationMode,
      attachment: attachment, background: background
    )
  }
}
