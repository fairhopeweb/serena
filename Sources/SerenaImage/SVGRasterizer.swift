public import SerenaRender

/// Pure-Swift vector SVG rasterizer with 4×4 supersampled exact winding/even-odd coverage
/// composited in premultiplied linear light into an sRGB `RGBA8Framebuffer`.
public enum SVGRasterizer {
  private static let maxInputBytes = 4 * 1_024 * 1_024
  internal static let maxElements = 8_192
  private static let maxNestingDepth = 64
  internal static let maxPathSegments = 65_536
  private static let maxTotalSegments = 262_144

  internal enum FillRule: Sendable, Equatable {
    case nonZero
    case evenOdd
  }

  internal enum LineCap: UInt8, Sendable, Equatable {
    case butt
    case round
    case square
  }

  internal enum LineJoin: UInt8, Sendable, Equatable {
    case miter
    case round
    case bevel
  }

  internal enum PaintLayer: UInt8, Sendable, Equatable {
    case primary
    case secondary
    case tertiary
  }

  internal enum PaintSource: Sendable, Equatable {
    case none
    case currentColor
    case explicit(SVGColor)
  }

  internal struct SVGColor: Sendable, Equatable {
    let r: Float
    let g: Float
    let b: Float
    let a: Float

    static let black = Self(r: 0, g: 0, b: 0, a: 1)
  }

  internal struct Affine2D: Sendable, Equatable {
    var a: Float
    var b: Float
    var c: Float
    var d: Float
    var tx: Float
    var ty: Float

    static let identity = Self(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    func apply(_ p: SIMD2<Float>) -> SIMD2<Float> {
      SIMD2(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty)
    }

    func concatenating(_ rhs: Affine2D) -> Affine2D {
      Self(
        a: a * rhs.a + c * rhs.b,
        b: b * rhs.a + d * rhs.b,
        c: a * rhs.c + c * rhs.d,
        d: b * rhs.c + d * rhs.d,
        tx: a * rhs.tx + c * rhs.ty + tx,
        ty: b * rhs.tx + d * rhs.ty + ty
      )
    }

    var averageScale: Float {
      let sx = (a * a + b * b).squareRoot()
      let sy = (c * c + d * d).squareRoot()
      return 0.5 * (sx + sy)
    }
  }

  internal struct GraphicsState: Sendable {
    var fill: PaintSource = .explicit(.black)
    var stroke: PaintSource = .none
    var strokeWidth: Float = 1.0
    var lineCap: LineCap = .butt
    var lineJoin: LineJoin = .miter
    var miterLimit: Float = 4.0
    var strokeDashArray: [Float] = []
    var strokeDashOffset: Float = 0.0
    var fillOpacity: Float = 1.0
    var strokeOpacity: Float = 1.0
    var opacity: Float = 1.0
    var fillRule: FillRule = .nonZero
    var layer: PaintLayer = .primary
    var transform: Affine2D = .identity
  }

  internal struct Edge: Sendable {
    let x0: Float
    let y0: Float
    let x1: Float
    let y1: Float
    let dir: Int
  }

  internal struct XMLTag: Sendable, Equatable {
    let name: String
    var attributes: [String: String]
    let isClosing: Bool
    let isSelfClosing: Bool
  }

  private static let hiddenContainers: Set<String> = [
    "defs", "clippath", "mask", "title", "desc", "metadata", "style", "symbol",
    "lineargradient", "radialgradient", "filter", "pattern",
  ]

  /// Rasterizes UTF-8 SVG markup into an `RGBA8Framebuffer` at `targetSize` (or intrinsic size).
  public static func rasterize(
    _ bytes: [UInt8],
    targetSize: (width: Int, height: Int)? = nil
  ) throws(ImageError) -> RGBA8Framebuffer {
    try rasterize(bytes, targetSize: targetSize, options: .default)
  }

  /// Rasterizes UTF-8 SVG markup with optical stroke-width and layered color `options`.
  public static func rasterize(
    _ bytes: [UInt8],
    targetSize: (width: Int, height: Int)? = nil,
    options: SVGRasterOptions
  ) throws(ImageError) -> RGBA8Framebuffer {
    guard !bytes.isEmpty else { throw .emptyInput }
    guard bytes.count <= maxInputBytes else {
      throw .corruptData("SVG input exceeds safety size limit")
    }
    if let size = targetSize {
      try ImageDecoder.validateDimensions(width: size.width, height: size.height)
    }

    let tags = try scanTags(bytes)
    return try rasterizeTags(tags, targetSize: targetSize, options: options)
  }

  static func thumbnail(
    _ bytes: [UInt8], sizing: ImageSizing
  ) throws(ImageError) -> DecodedBoundedImage {
    guard bytes.count <= maxInputBytes else {
      throw .corruptData("SVG input exceeds safety size limit")
    }
    var tags = try scanTags(bytes)
    guard let index = tags.firstIndex(where: { !$0.isClosing && $0.name == "svg" }) else {
      throw .invalidHeader("Missing <svg> root element")
    }
    let root = tags[index]
    let (width, height, _) = try resolveViewport(attributes: root.attributes, targetSize: nil)
    let size = sizing.size(width: width, height: height)
    if root.attributes["viewbox"] == nil {
      tags[index].attributes["viewbox"] = "0 0 \(width) \(height)"
    }
    let image = try rasterizeTags(tags, targetSize: size, options: .default)
    return DecodedBoundedImage(scaled: image, width: width, height: height)
  }

  internal static func rasterizeTags(
    _ tags: [XMLTag],
    targetSize: (width: Int, height: Int)?,
    options: SVGRasterOptions
  ) throws(ImageError) -> RGBA8Framebuffer {
    if let size = targetSize {
      try ImageDecoder.validateDimensions(width: size.width, height: size.height)
    }
    guard let svgIdx = tags.firstIndex(where: { !$0.isClosing && $0.name == "svg" }) else {
      throw .invalidHeader("Missing <svg> root element")
    }
    let rootTag = tags[svgIdx]
    let (outWidth, outHeight, viewBoxTransform) = try resolveViewport(
      attributes: rootTag.attributes,
      targetSize: targetSize
    )

    var linear = LinearFramebuffer(width: outWidth, height: outHeight)
    var rootState = GraphicsState()
    rootState.transform = viewBoxTransform
    applyAttributes(rootTag.attributes, to: &rootState)
    if rootTag.isSelfClosing {
      return encodeStraightSRGB(linear)
    }

    try walkElements(
      tags: tags,
      startIndex: svgIdx + 1,
      rootState: rootState,
      options: options,
      into: &linear
    )
    return encodeStraightSRGB(linear)
  }

  private static func walkElements(
    tags: [XMLTag],
    startIndex: Int,
    rootState: GraphicsState,
    options: SVGRasterOptions,
    into linear: inout LinearFramebuffer
  ) throws(ImageError) {
    var stateStack: [GraphicsState] = [rootState]
    var nameStack: [String] = ["svg"]
    var hiddenDepth = 0
    var elementCount = 1
    var totalSegments = 0

    for idx in startIndex..<tags.count {
      let tag = tags[idx]
      if tag.isClosing {
        if let last = nameStack.last, last == tag.name {
          nameStack.removeLast()
          if hiddenDepth > 0 && hiddenContainers.contains(tag.name) {
            hiddenDepth -= 1
          }
          if stateStack.count > 1 {
            stateStack.removeLast()
          }
          if nameStack.isEmpty { break }
        }
        continue
      }

      elementCount += 1
      guard elementCount <= maxElements else {
        throw .corruptData("SVG element count exceeded safety limit")
      }
      if !tag.isSelfClosing {
        guard nameStack.count < maxNestingDepth else {
          throw .corruptData("SVG nesting depth exceeded safety limit")
        }
      }

      let isHidden = hiddenContainers.contains(tag.name)
      var nextState = stateStack[stateStack.count - 1]
      applyAttributes(tag.attributes, to: &nextState)

      if hiddenDepth == 0 && !isHidden {
        try renderElement(
          tag.name,
          attributes: tag.attributes,
          state: nextState,
          options: options,
          totalSegments: &totalSegments,
          into: &linear
        )
      }

      if !tag.isSelfClosing {
        nameStack.append(tag.name)
        stateStack.append(nextState)
        if isHidden { hiddenDepth += 1 }
      }
    }
  }

  private static func resolveViewport(
    attributes: [String: String],
    targetSize: (width: Int, height: Int)?
  ) throws(ImageError) -> (Int, Int, Affine2D) {
    let viewBox = attributes["viewbox"].flatMap(parseViewBox)
    let attrW = attributes["width"].flatMap(parseLength)
    let attrH = attributes["height"].flatMap(parseLength)

    let outW: Int
    let outH: Int
    if let target = targetSize {
      outW = target.width
      outH = target.height
    } else {
      let rawW = attrW ?? viewBox?.2 ?? 256.0
      let rawH = attrH ?? viewBox?.3 ?? 256.0
      guard rawW.isFinite && rawH.isFinite && rawW > 0 && rawH > 0 else {
        throw .invalidHeader("Invalid SVG dimensions")
      }
      let fW = rawW.rounded(.up)
      let fH = rawH.rounded(.up)
      guard fW <= Float(ImageDecoder.maxDimension) && fH <= Float(ImageDecoder.maxDimension) else {
        throw .dimensionsTooLarge(
          width: Int(min(fW, 1_000_000_000.0)),
          height: Int(min(fH, 1_000_000_000.0))
        )
      }
      outW = max(Int(fW), 1)
      outH = max(Int(fH), 1)
      try ImageDecoder.validateDimensions(width: outW, height: outH)
    }

    guard let vb = viewBox else {
      return (outW, outH, .identity)
    }
    guard vb.2 > 0 && vb.3 > 0 && vb.0.isFinite && vb.1.isFinite && vb.2.isFinite && vb.3.isFinite
    else {
      throw .invalidHeader("Invalid SVG viewBox")
    }

    let par = (attributes["preserveaspectratio"] ?? "").lowercased()
    if par.contains("none") {
      let sx = Float(outW) / vb.2
      let sy = Float(outH) / vb.3
      return (outW, outH, Affine2D(a: sx, b: 0, c: 0, d: sy, tx: -vb.0 * sx, ty: -vb.1 * sy))
    }
    let scale = min(Float(outW) / vb.2, Float(outH) / vb.3)
    let padX = (Float(outW) - vb.2 * scale) * 0.5
    let padY = (Float(outH) - vb.3 * scale) * 0.5
    return (
      outW, outH,
      Affine2D(a: scale, b: 0, c: 0, d: scale, tx: padX - vb.0 * scale, ty: padY - vb.1 * scale)
    )
  }
}

extension SVGRasterizer {
  private static func renderElement(
    _ name: String,
    attributes: [String: String],
    state: GraphicsState,
    options: SVGRasterOptions,
    totalSegments: inout Int,
    into target: inout LinearFramebuffer
  ) throws(ImageError) {
    let subpaths: [([SIMD2<Float>], Bool)]
    switch name {
    case "path":
      guard let d = attributes["d"] else { return }
      subpaths = try buildPathSubpaths(d: d, transform: state.transform)
    case "rect":
      subpaths = try buildRectSubpaths(attributes: attributes, transform: state.transform)
    case "circle":
      subpaths = try buildCircleSubpaths(attributes: attributes, transform: state.transform)
    case "ellipse":
      subpaths = try buildEllipseSubpaths(attributes: attributes, transform: state.transform)
    case "line":
      subpaths = buildLineSubpaths(attributes: attributes, transform: state.transform)
    case "polygon":
      subpaths = try buildPolygonSubpaths(
        attributes: attributes,
        closed: true,
        transform: state.transform
      )
    case "polyline":
      subpaths = try buildPolygonSubpaths(
        attributes: attributes,
        closed: false,
        transform: state.transform
      )
    default:
      return
    }
    guard !subpaths.isEmpty else { return }
    for (points, _) in subpaths {
      totalSegments += points.count
      guard totalSegments <= maxTotalSegments else {
        throw .corruptData("SVG cumulative segment budget exceeded")
      }
    }

    paintElement(subpaths: subpaths, state: state, options: options, into: &target)
  }

  private static func paintElement(
    subpaths: [([SIMD2<Float>], Bool)],
    state: GraphicsState,
    options: SVGRasterOptions,
    into target: inout LinearFramebuffer
  ) {
    if let resolved = resolvePaint(
      state.fill, layer: state.layer, elementOpacity: state.opacity, options: options
    ) {
      let elemOpacity = resolved.promotedOpacity ? 1.0 : state.opacity
      let fillAlpha = clamp01(resolved.color.a * state.fillOpacity * elemOpacity)
      if fillAlpha > 0 {
        rasterizeEdges(
          buildFillEdges(from: subpaths),
          color: resolved.color,
          effectiveAlpha: fillAlpha,
          fillRule: state.fillRule,
          into: &target
        )
      }
    }

    if state.strokeWidth > 0,
      let resolved = resolvePaint(
        state.stroke, layer: state.layer, elementOpacity: state.opacity, options: options
      )
    {
      let elemOpacity = resolved.promotedOpacity ? 1.0 : state.opacity
      let strokeAlpha = clamp01(resolved.color.a * state.strokeOpacity * elemOpacity)
      if strokeAlpha > 0 {
        let baseStroke = options.sanitizedStrokeWidthOverride ?? state.strokeWidth
        let effectiveStroke = baseStroke * options.sanitizedStrokeWidthScale
        let avgScale = state.transform.averageScale
        let halfWidth = max(effectiveStroke * avgScale * 0.5, 0.25)
        let strokeSubpaths: [([SIMD2<Float>], Bool)] =
          if !state.strokeDashArray.isEmpty && avgScale > 1e-4 {
            dashSubpaths(
              subpaths,
              dashArray: state.strokeDashArray.map { $0 * avgScale },
              dashOffset: state.strokeDashOffset * avgScale
            )
          } else {
            subpaths
          }
        rasterizeEdges(
          buildStrokeEdges(
            from: strokeSubpaths,
            halfWidth: halfWidth,
            lineCap: state.lineCap,
            lineJoin: state.lineJoin,
            miterLimit: state.miterLimit
          ),
          color: resolved.color,
          effectiveAlpha: strokeAlpha,
          fillRule: .nonZero,
          into: &target
        )
      }
    }
  }
}

extension SVGRasterizer {
  internal static func applyAttributes(
    _ rawAttrs: [String: String],
    to state: inout GraphicsState
  ) {
    var attrs = rawAttrs
    if let style = rawAttrs["style"] {
      for decl in style.split(separator: ";") {
        guard let colon = decl.firstIndex(of: ":") else { continue }
        let k = decl[..<colon].trimmingASCIIWhitespace().lowercased()
        let v = decl[decl.index(after: colon)...].trimmingASCIIWhitespace()
        if !k.isEmpty { attrs[k] = v }
      }
    }
    if let fillVal = attrs["fill"] { state.fill = parsePaint(fillVal) }
    if let strokeVal = attrs["stroke"] { state.stroke = parsePaint(strokeVal) }
    if let sw = attrs["stroke-width"].flatMap(parseFloat), sw.isFinite && sw >= 0 {
      state.strokeWidth = sw
    }
    applyStrokeStyleAttributes(attrs, to: &state)
    if let fo = attrs["fill-opacity"].flatMap(parseFloat), fo.isFinite {
      state.fillOpacity = clamp01(fo)
    }
    if let so = attrs["stroke-opacity"].flatMap(parseFloat), so.isFinite {
      state.strokeOpacity = clamp01(so)
    }
    if let op = attrs["opacity"].flatMap(parseFloat), op.isFinite {
      state.opacity *= clamp01(op)
    }
    if let rule = attrs["fill-rule"]?.trimmingASCIIWhitespace().lowercased() {
      if rule == "evenodd" {
        state.fillRule = .evenOdd
      } else if rule == "nonzero" {
        state.fillRule = .nonZero
      }
    }
    if let tf = attrs["transform"] {
      state.transform = state.transform.concatenating(parseTransform(tf))
    }
  }

  private static func applyStrokeStyleAttributes(
    _ attrs: [String: String],
    to state: inout GraphicsState
  ) {
    if let cap = attrs["stroke-linecap"]?.trimmingASCIIWhitespace().lowercased() {
      switch cap {
      case "butt": state.lineCap = .butt
      case "round": state.lineCap = .round
      case "square": state.lineCap = .square
      default: break
      }
    }
    if let join = attrs["stroke-linejoin"]?.trimmingASCIIWhitespace().lowercased() {
      switch join {
      case "miter": state.lineJoin = .miter
      case "round": state.lineJoin = .round
      case "bevel": state.lineJoin = .bevel
      default: break
      }
    }
    if let ml = attrs["stroke-miterlimit"].flatMap(parseFloat), ml.isFinite && ml >= 1.0 {
      state.miterLimit = ml
    }
    if let dashRaw = attrs["stroke-dasharray"] {
      state.strokeDashArray = parseDashArray(dashRaw)
    }
    if let dashOff = attrs["stroke-dashoffset"].flatMap(parseFloat), dashOff.isFinite {
      state.strokeDashOffset = dashOff
    }
    if let layer = attrs["data-layer"]?.trimmingASCIIWhitespace().lowercased() {
      switch layer {
      case "primary": state.layer = .primary
      case "secondary": state.layer = .secondary
      case "tertiary": state.layer = .tertiary
      default: break
      }
    }
  }

  internal static func parseLength(_ text: String) -> Float? {
    var trimmed = text.trimmingASCIIWhitespace().lowercased()
    if trimmed.hasSuffix("%") { return nil }
    if trimmed.hasSuffix("px") {
      trimmed = String(trimmed.dropLast(2))
    }
    return Float(trimmed)
  }

  internal static func parseFloat(_ text: String) -> Float? {
    Float(text.trimmingASCIIWhitespace())
  }

  internal static func clamp01(_ value: Float) -> Float {
    guard value.isFinite else { return 0.0 }
    return min(max(value, 0.0), 1.0)
  }
}
