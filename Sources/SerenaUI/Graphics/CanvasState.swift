internal import SerenaCore
internal import SerenaLayout
public import SerenaRuntime

extension GraphicsContext {
  /// Column-vector affine transform with translation in local points.
  public struct Transform: BitwiseCopyable, Sendable, Hashable {
    internal var matrix: HitTransform

    public init(
      a: Float = 1, b: Float = 0, c: Float = 0, d: Float = 1, tx: Float = 0, ty: Float = 0
    ) {
      matrix = HitTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
    }

    public static let identity = Self()

    public func applying(to point: SIMD2<Float>) -> SIMD2<Float> {
      matrix.apply(to: point)
    }

    public func concatenating(_ other: Self) -> Self {
      var copy = self
      copy.matrix = matrix.concatenating(other.matrix)
      return copy
    }

    /// Largest singular value bounds the error of local-space curve subdivision.
    internal var magnification: Float {
      let m = matrix
      let x = SIMD2(m.a + m.d, m.b - m.c)
      let y = SIMD2(m.a - m.d, m.b + m.c)
      return ((x * x).sum().squareRoot() + (y * y).sum().squareRoot()) / 2
    }
  }

  public mutating func concatenate(_ other: Transform) {
    transform = transform.concatenating(other)
  }

  public mutating func translateBy(x: Float, y: Float) {
    concatenate(Transform(tx: x, ty: y))
  }

  public mutating func scaleBy(x: Float, y: Float) {
    concatenate(Transform(a: x, d: y))
  }

  public mutating func rotate(by angle: Angle) {
    let c = Float(SerenaMath.cos(angle.radians))
    let s = Float(SerenaMath.sin(angle.radians))
    concatenate(Transform(a: c, b: s, c: -s, d: c))
  }

  internal struct Clip: Equatable, Sendable {
    let contours: [PathTessellator.FlattenedSubpath]
    let style: FillStyle
  }

  /// Intersects the current clip with the filled path, fixed in canvas coordinates.
  public mutating func clip(to path: Path, style: FillStyle = .winding) {
    let lines = PathTessellator.flatten(path.elements, forFill: true, scale: drawingScale)
    clips.append(Clip(contours: Self.transformed(lines, by: transform), style: style))
  }

  /// Draws into an isolated layer. The parent's opacity and clip apply once on composition.
  public mutating func withLayer(_ draw: (inout Self) throws -> Void) rethrows {
    var layer = self
    layer.primitives = []
    layer.opacity = 1
    layer.clips = []
    try draw(&layer)
    guard !layer.primitives.isEmpty, visible else { return }
    let start = primitives.count
    command(.begin(opacity: opacity))
    primitives.append(contentsOf: layer.primitives)
    let bounded =
      !clips.isEmpty && layer.primitives.allSatisfy { CanvasDrawing.bounds(of: $0) != nil }
    finishLayer(from: start, edges: bounded ? CanvasDrawing.bounds(of: layer.primitives) : nil)
  }

  internal var drawingScale: Float { displayScale * transform.magnification }

  internal var visible: Bool {
    opacity > 0 && transform.matrix.inverse != nil
      && !clips.contains(where: { $0.contours.isEmpty })
  }

  internal mutating func command(_ op: CanvasDrawing.Command) {
    primitives.append(.drawing(CanvasDrawing(op)))
  }

  internal mutating func finishLayer(from start: Int, edges: SIMD4<Float>? = nil) {
    for clip in clips {
      // Restrict mask geometry to the actual draw and its antialiasing fringe.
      let pad = 2 / max(displayScale, 0.001)
      let box = edges.map { $0 + SIMD4(-pad, -pad, pad, pad) }
      let mask = PathFill.triangles(
        clip.contours, style: clip.style, color: .white, clippingTo: box)
      guard !mask.isEmpty else {
        primitives.removeLast(primitives.count - start)
        return
      }
      command(.begin(mask: true))
      primitives.append(contentsOf: mask)
      command(.end)
    }
    command(.end)
  }

  /// Direct primitives retain their analytic renderer. Factor the linear transform
  /// into a rotation, signed scales and another rotation for a general shear.
  public mutating func append(_ primitive: CanvasPrimitive) {
    guard visible else { return }
    if transform == .identity && opacity == 1 && clips.isEmpty {
      primitives.append(primitive)
      return
    }
    let start = primitives.count
    let m = transform.matrix
    if let baked = primitive.baked(transform: m, opacity: opacity) {
      if !clips.isEmpty { command(.begin()) }
      primitives.append(baked)
      if !clips.isEmpty { finishLayer(from: start, edges: CanvasDrawing.bounds(of: baked)) }
      return
    }
    let offset = SIMD2(m.tx, m.ty)
    let translated = primitive.translated(by: offset)
    let linear = m.a != 1 || m.d != 1 || m.b != 0 || m.c != 0
    let group = opacity != 1 || !clips.isEmpty
    if group { command(.begin(opacity: opacity)) }
    if linear {
      let x = SIMD2(m.a + m.d, m.b - m.c)
      let y = SIMD2(m.a - m.d, m.b + m.c)
      let r = (x * x).sum().squareRoot()
      let s = (y * y).sum().squareRoot()
      let alpha = SerenaMath.atan2(x.y, x.x)
      let beta = s == 0 ? alpha : SerenaMath.atan2(y.y, y.x)
      let scale = SIMD2((r + s) / 2, (r - s) / 2)
      command(.begin(pivot: offset, scale: scale, rotation: (alpha + beta) / 2))
      if alpha != beta { command(.begin(pivot: offset, rotation: (alpha - beta) / 2)) }
      primitives.append(translated)
      if alpha != beta { command(.end) }
      command(.end)
    } else {
      primitives.append(translated)
    }
    if group { finishLayer(from: start) }
  }
}

extension CanvasPrimitive {
  /// Fold scale and opacity into simple draws without allocating a composition target.
  /// A fill and border that overlap need the group to apply opacity exactly once.
  fileprivate func baked(transform m: HitTransform, opacity: Float) -> Self? {
    if case .triangle(let a, let b, let c, let color, let mask, let d) = self {
      return .triangle(
        p0: m.apply(to: a), p1: m.apply(to: b), p2: m.apply(to: c),
        fill: color.scaledOpacity(by: opacity), aaEdgeMask: mask, fourth: d.map(m.apply))
    }
    guard m.b == 0, m.c == 0, m.a > 0, m.d > 0 else { return nil }
    func canFold(_ fill: Color, _ edge: Color, _ width: Float) -> Bool {
      opacity == 1 || fill.alpha == 0 || edge.alpha == 0 || width == 0
    }
    switch self {
    case .rect(let p, let size, let fill, let edge, let w, let radii):
      guard m.a == m.d || (w == 0 && radii == .zero), canFold(fill, edge, w) else { return nil }
      return .rect(
        origin: m.apply(to: p), size: size * SIMD2(m.a, m.d), fill: fill.scaledOpacity(by: opacity),
        borderColor: edge.scaledOpacity(by: opacity), borderWidth: w * m.a, cornerRadii: radii * m.a
      )
    case .circle(let p, let r, let fill, let edge, let w):
      guard m.a == m.d, canFold(fill, edge, w) else { return nil }
      return .circle(
        center: m.apply(to: p), radius: r * m.a, fill: fill.scaledOpacity(by: opacity),
        borderColor: edge.scaledOpacity(by: opacity), borderWidth: w * m.a)
    case .capsule(let p, let size, let fill, let edge, let w, let continuous):
      guard m.a == m.d, canFold(fill, edge, w) else { return nil }
      return .capsule(
        origin: m.apply(to: p), size: size * m.a, fill: fill.scaledOpacity(by: opacity),
        borderColor: edge.scaledOpacity(by: opacity), borderWidth: w * m.a, continuous: continuous)
    case .line(let a, let b, let w, let color):
      guard m.a == m.d else { return nil }
      return .line(
        from: m.apply(to: a), to: m.apply(to: b), width: w * m.a,
        color: color.scaledOpacity(by: opacity))
    case .triangle, .text, .image, .drawing: return nil
    }
  }

  fileprivate func translated(by d: SIMD2<Float>) -> Self {
    switch self {
    case .rect(let p, let size, let fill, let edge, let w, let radii):
      return .rect(
        origin: p + d, size: size, fill: fill, borderColor: edge, borderWidth: w,
        cornerRadii: radii)
    case .circle(let p, let r, let fill, let edge, let w):
      return .circle(center: p + d, radius: r, fill: fill, borderColor: edge, borderWidth: w)
    case .capsule(let p, let size, let fill, let edge, let w, let continuous):
      return .capsule(
        origin: p + d, size: size, fill: fill, borderColor: edge, borderWidth: w,
        continuous: continuous)
    case .line(let a, let b, let w, let color):
      return .line(from: a + d, to: b + d, width: w, color: color)
    case .triangle(let a, let b, let c, let fill, let mask, let q):
      return .triangle(
        p0: a + d, p1: b + d, p2: c + d, fill: fill, aaEdgeMask: mask,
        fourth: q.map { $0 + d })
    case .image(let image, var rect):
      rect.x += d.x
      rect.y += d.y
      return .image(image, rect: rect)
    case .text(let text, let style, let origin, let width):
      return .text(text, style: style, origin: origin + d, maxWidth: width)
    case .drawing:
      return self
    }
  }
}
