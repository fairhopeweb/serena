private import Synchronization

/// Line metrics in logical points, relative to the top of the measured paragraph.
@frozen
public struct TextMeasurement: BitwiseCopyable, Sendable, Equatable {
  public let width: Float
  public let height: Float
  public let firstBaseline: Float?
  public let lastBaseline: Float?
  public let wasTruncated: Bool

  init(_ layout: TextLayout) {
    width = layout.width
    height = layout.height
    firstBaseline = layout.firstBaseline
    lastBaseline = layout.lastBaseline
    wasTruncated = layout.wasTruncated
  }
}

/// Reusable, thread-safe text measurement using bundled fonts and process registrations.
/// Each instance has an independent shape and wrap cache and requires no window or renderer.
public final class TextMeasurer: Sendable {
  private let system = Mutex(TextSystem())

  public init() {}

  public func measure(
    _ text: String,
    spans: [TextSpan] = [],
    style: TextStyle = .init(),
    maxWidth: Float? = nil
  ) -> TextMeasurement {
    system.withLock { textSystem in
      TextMeasurement(
        textSystem.layout(text: text, spans: spans, style: style, maxWidth: maxWidth)
      )
    }
  }
}
