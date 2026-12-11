private import SerenaA11y
public import SerenaCore
public import SerenaImage
private import SerenaLayout
private import SerenaRender
public import SerenaRuntime

/// Built-in monochrome SMIL animated SVG starter symbols ready for drop-in use via
/// `AnimatedSymbolView(symbol:)` or `Image(animatedSymbol:)`.
public enum BuiltInAnimatedSymbol: String, Sendable, Equatable, Hashable, CaseIterable {
  /// Rotating crisp stroke spinner arc with breathing dash-offset motion.
  case spinner
  /// Expanding and fading concentric sonar pulse ring.
  case pulseRing
  /// Three monochrome vertical equalizer bars oscillating with cubic spline easing.
  case waveformPulse

  /// Bounded SMIL SVG markup for this built-in animated symbol.
  public var svgMarkup: String {
    switch self {
    case .spinner:
      return """
        <svg viewBox="0 0 24 24" width="24" height="24">
          <g fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round">
            <animateTransform attributeName="transform" type="rotate"
              from="0 12 12" to="360 12 12" dur="1s" repeatCount="indefinite"/>
            <circle cx="12" cy="12" r="8.5" stroke-dasharray="36 24">
              <animate attributeName="stroke-dashoffset"
                values="0;-30;-60" dur="1.4s" repeatCount="indefinite"/>
            </circle>
          </g>
        </svg>
        """
    case .pulseRing:
      return """
        <svg viewBox="0 0 24 24" width="24" height="24">
          <circle cx="12" cy="12" r="3.5" fill="currentColor"/>
          <g transform="translate(12 12)">
            <circle cx="0" cy="0" r="4.5" fill="none" stroke="currentColor" stroke-width="1.8">
              <animateTransform attributeName="transform" type="scale"
                from="0.8" to="2.2" dur="1.2s" repeatCount="indefinite"/>
              <animate attributeName="opacity"
                from="0.95" to="0.0" dur="1.2s" repeatCount="indefinite"/>
            </circle>
          </g>
        </svg>
        """
    case .waveformPulse:
      return """
        <svg viewBox="0 0 24 24" width="24" height="24" fill="currentColor">
          <g transform="translate(6 12)">
            <rect x="-1.5" y="-6" width="3" height="12" rx="1.5">
              <animateTransform attributeName="transform" type="scale"
                values="1 0.35;1 1.0;1 0.35" keyTimes="0;0.5;1"
                calcMode="spline" keySplines="0.4 0 0.2 1;0.4 0 0.2 1"
                dur="0.9s" repeatCount="indefinite"/>
            </rect>
          </g>
          <g transform="translate(12 12)">
            <rect x="-1.5" y="-8" width="3" height="16" rx="1.5">
              <animateTransform attributeName="transform" type="scale"
                values="1 1.0;1 0.3;1 1.0" keyTimes="0;0.5;1"
                calcMode="spline" keySplines="0.4 0 0.2 1;0.4 0 0.2 1"
                dur="0.9s" repeatCount="indefinite"/>
            </rect>
          </g>
          <g transform="translate(18 12)">
            <rect x="-1.5" y="-6" width="3" height="12" rx="1.5">
              <animateTransform attributeName="transform" type="scale"
                values="1 0.4;1 0.95;1 0.4" keyTimes="0;0.5;1"
                calcMode="spline" keySplines="0.4 0 0.2 1;0.4 0 0.2 1"
                dur="0.9s" begin="0.15s" repeatCount="indefinite"/>
            </rect>
          </g>
        </svg>
        """
    }
  }

  /// Compiles this built-in symbol into an `AnimatedSVGIcon`.
  public func compiledIcon() -> AnimatedSVGIcon {
    do {
      return try SMILIconCompiler.compile(svgMarkup)
    } catch {
      preconditionFailure("BuiltInAnimatedSymbol.\(rawValue) failed SMIL compilation: \(error)")
    }
  }
}

/// Declarative view displaying a bounded monochrome SMIL animated SVG icon backed by
/// `SerenaImage.AnimatedSVGIcon` and double-buffered `AnimatedIconTileCache`.
public struct AnimatedSymbolView: PrimitiveView, Sendable, Equatable, ViewLowerable, PaintedLeafView
{
  public let icon: AnimatedSVGIcon?
  public let name: String
  public let size: Float
  public let color: Color?
  public let time: Double
  internal let provenance: SourceProvenance

  public init(
    svg: String,
    name: String = "animated-symbol",
    size: Float = 24.0,
    color: Color? = nil,
    time: Double = 0.0,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.icon = try? SMILIconCompiler.compile(svg)
    self.name = name
    self.size = (size.isFinite && size > 0.0) ? min(size, 512.0) : 24.0
    self.color = color
    self.time = time.isFinite ? max(time, 0.0) : 0.0
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public init(
    symbol: BuiltInAnimatedSymbol,
    size: Float = 24.0,
    color: Color? = nil,
    time: Double = 0.0,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.icon = symbol.compiledIcon()
    self.name = symbol.rawValue
    self.size = (size.isFinite && size > 0.0) ? min(size, 512.0) : 24.0
    self.color = color
    self.time = time.isFinite ? max(time, 0.0) : 0.0
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public init(
    icon: AnimatedSVGIcon,
    name: String = "animated-symbol",
    size: Float = 24.0,
    color: Color? = nil,
    time: Double = 0.0,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.icon = icon
    self.name = name
    self.size = (size.isFinite && size > 0.0) ? min(size, 512.0) : 24.0
    self.color = color
    self.time = time.isFinite ? max(time, 0.0) : 0.0
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Current SMIL playback progression state at `time`.
  public var frameState: AnimatedIconFrameState {
    icon?.frameState(at: time) ?? .finished
  }

  /// Returns a copy of this view sampled at `timestamp` seconds.
  public func atTime(_ timestamp: Double) -> Self {
    if let icon {
      return Self(icon: icon, name: name, size: size, color: color, time: timestamp)
    }
    return self
  }

  /// Evaluates and caches the `RGBA8Framebuffer` for `timestamp` at integer pixel dimension `px`.
  package func rasterizeFrame(
    at timestamp: Double? = nil,
    pixelSize: Int? = nil,
    cache: AnimatedIconTileCache = .shared
  ) -> AnimatedIconCacheFrame? {
    guard let icon else { return nil }
    let t = timestamp ?? time
    let px = min(max(pixelSize ?? Int(size.rounded(.up)), 1), 512)
    let options = SVGRasterOptions(
      currentColor: SIMD4<Float>(1.0, 1.0, 1.0, 1.0),
      preserveMulticolor: false
    )
    return try? cache.renderFrame(
      icon: icon, at: t, size: (width: px, height: px), options: options)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.width = .points(size)
    base.layout.height = .points(size)
    base.role = .image
    base.label = name
    base.assigned.formUnion([.width, .height, .role, .label])

    let scale = max(session.scale, 1.0)
    let px = min(max(Int((size * scale).rounded(.up)), 1), 512)
    let tintColor =
      color
      ?? overlayPatch?.textColor
      ?? session.environment.theme.palette.foreground

    if let frame = rasterizeFrame(at: time, pixelSize: px) {
      let key = ImageKey.from(
        bytes: frame.framebuffer.bytes,
        targetWidth: frame.framebuffer.width,
        targetHeight: frame.framebuffer.height
      )
      base.visual.image = NodeImage(
        key: key,
        framebuffer: frame.framebuffer,
        contentMode: .fit,
        tint: tintColor,
        nearest: false
      )
    }
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(path: nodePath, patch: merged, text: nil, provenance: provenance)
    ]
  }
}

extension Image {
  /// Rasterizes a bounded SMIL animated SVG icon at `time` seconds via `SMILIconCompiler` and
  /// `AnimatedIconTileCache`.
  public init?(
    animatedSVG: String,
    name: String = "animated-svg",
    size: Int = 24,
    time: Double = 0.0,
    tint: Color? = nil,
    contentMode: ImageContentMode = .fit,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    guard size > 0, let icon = try? SMILIconCompiler.compile(animatedSVG) else {
      return nil
    }
    let options = SVGRasterOptions(
      currentColor: SIMD4<Float>(1.0, 1.0, 1.0, 1.0),
      preserveMulticolor: false
    )
    guard
      let cached = try? AnimatedIconTileCache.shared.renderFrame(
        icon: icon,
        at: time.isFinite ? max(time, 0.0) : 0.0,
        size: (width: size, height: size),
        options: options
      )
    else {
      return nil
    }
    let key = ImageKey.from(
      bytes: cached.framebuffer.bytes,
      targetWidth: cached.framebuffer.width,
      targetHeight: cached.framebuffer.height
    )
    self.init(
      framebuffer: cached.framebuffer,
      key: key,
      contentMode: contentMode,
      tint: tint,
      nearest: false,
      fileID: fileID,
      line: line,
      column: column
    )
    self.defaultAccessibilityLabel = name
  }

  /// Rasterizes a built-in SMIL animated starter symbol at `time` seconds.
  public init?(
    animatedSymbol: BuiltInAnimatedSymbol,
    size: Int = 24,
    time: Double = 0.0,
    tint: Color? = nil,
    contentMode: ImageContentMode = .fit,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.init(
      animatedSVG: animatedSymbol.svgMarkup,
      name: animatedSymbol.rawValue,
      size: size,
      time: time,
      tint: tint,
      contentMode: contentMode,
      fileID: fileID,
      line: line,
      column: column
    )
  }
}
