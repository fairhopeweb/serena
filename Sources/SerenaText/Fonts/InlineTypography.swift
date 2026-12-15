public import SerenaCore

/// Advance before and after a span in its writing direction.
@frozen
public struct HorizontalInsets: BitwiseCopyable, Sendable, Hashable {
  public var leading: Float
  public var trailing: Float

  public init(leading: Float = 0, trailing: Float = 0) {
    self.leading = leading
    self.trailing = trailing
  }
}

/// An object replacement character (U+FFFC) reserves this box in the text flow.
@frozen
public struct InlineAttachmentMetrics: BitwiseCopyable, Sendable, Hashable {
  @frozen
  public enum BaselineAlignment: UInt8, BitwiseCopyable, Sendable, Hashable {
    case baseline
    case xHeightCentered
  }

  public var id: UInt64
  public var width: Float
  public var ascent: Float
  public var descent: Float
  public var baselineAlignment: BaselineAlignment

  public init(
    id: UInt64,
    width: Float,
    ascent: Float,
    descent: Float = 0,
    baselineAlignment: BaselineAlignment = .baseline
  ) {
    self.id = id
    self.width = width
    self.ascent = ascent
    self.descent = descent
    self.baselineAlignment = baselineAlignment
  }
}

/// Paint for the visual fragments of a text span. Vertical padding extends only the paint.
@frozen
public struct TextSpanDecoration: BitwiseCopyable, Sendable, Hashable {
  @frozen
  public enum Alignment: UInt8, BitwiseCopyable, Sendable, Hashable {
    case text
    case line
  }

  public var fill: Color
  public var hoverFill: Color?
  public var borderColor: Color?
  public var hoverBorderColor: Color?
  public var borderWidth: Float
  public var cornerRadius: Float
  public var continuousCorners: Bool
  public var verticalPadding: Float
  public var alignment: Alignment

  public init(
    fill: Color,
    hoverFill: Color? = nil,
    borderColor: Color? = nil,
    hoverBorderColor: Color? = nil,
    borderWidth: Float = 0,
    cornerRadius: Float = 0,
    continuousCorners: Bool = false,
    verticalPadding: Float = 0,
    alignment: Alignment = .text
  ) {
    self.fill = fill
    self.hoverFill = hoverFill
    self.borderColor = borderColor
    self.hoverBorderColor = hoverBorderColor
    self.borderWidth = borderWidth
    self.cornerRadius = cornerRadius
    self.continuousCorners = continuousCorners
    self.verticalPadding = verticalPadding
    self.alignment = alignment
  }
}

extension TextSpan {
  /// Geometry identity shared between shape, wrap and view layout caches.
  package var layoutProjection: Self {
    var value = self
    value.background = nil
    value.color = nil
    value.underline = nil
    value.strikethrough = nil
    return value
  }
}

extension TextStyle {
  package var layoutProjection: Self {
    var value = self
    value.color = .black
    value.underline = false
    value.strikethrough = false
    value.baselineOffset = 0
    return value
  }
}
