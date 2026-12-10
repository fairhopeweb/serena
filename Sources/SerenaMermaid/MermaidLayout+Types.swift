/// Axis-aligned 2D rectangle in diagram points.
@frozen
public struct MermaidRect: BitwiseCopyable, Sendable, Equatable, Hashable {
  public var x: Float
  public var y: Float
  public var width: Float
  public var height: Float

  public static let zero = MermaidRect(x: 0, y: 0, width: 0, height: 0)

  @inlinable
  public init(x: Float, y: Float, width: Float, height: Float) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
}

/// Positioned 2D node produced by `MermaidLayout`.
public struct MermaidLayoutNode: Sendable, Equatable {
  public let id: String
  public let label: String
  public let shape: MermaidNodeShape
  public let rect: MermaidRect
  public let members: [String]
  public let colorIndex: Int
  public let depth: Int

  public init(
    id: String,
    label: String,
    shape: MermaidNodeShape,
    rect: MermaidRect,
    members: [String] = [],
    colorIndex: Int = 0,
    depth: Int = 0
  ) {
    self.id = id
    self.label = label
    self.shape = shape
    self.rect = rect
    self.members = members
    self.colorIndex = colorIndex
    self.depth = depth
  }
}

/// Routed 2D polyline edge produced by `MermaidLayout`.
public struct MermaidLayoutEdge: Sendable, Equatable {
  public let fromID: String
  public let toID: String
  public let points: [SIMD2<Float>]
  public let label: String?
  public let labelPosition: SIMD2<Float>?
  public let style: MermaidEdgeStyle
  public let hasArrow: Bool

  public init(
    fromID: String,
    toID: String,
    points: [SIMD2<Float>],
    label: String? = nil,
    labelPosition: SIMD2<Float>? = nil,
    style: MermaidEdgeStyle = .solid,
    hasArrow: Bool = true
  ) {
    self.fromID = fromID
    self.toID = toID
    self.points = points
    self.label = label
    self.labelPosition = labelPosition
    self.style = style
    self.hasArrow = hasArrow
  }
}

/// Bounding box for a laid-out flowchart subgraph or container.
public struct MermaidLayoutGroup: Sendable, Equatable {
  public let id: String
  public let title: String
  public let rect: MermaidRect

  public init(id: String, title: String, rect: MermaidRect) {
    self.id = id
    self.title = title
    self.rect = rect
  }
}

/// Radial wedge geometry for a Mermaid pie chart slice.
public struct MermaidPieSlice: Sendable, Equatable {
  public let label: String
  public let value: Double
  public let percentage: Double
  public let center: SIMD2<Float>
  public let radius: Float
  public let startAngle: Float
  public let endAngle: Float
  public let colorIndex: Int

  public init(
    label: String,
    value: Double,
    percentage: Double,
    center: SIMD2<Float>,
    radius: Float,
    startAngle: Float,
    endAngle: Float,
    colorIndex: Int
  ) {
    self.label = label
    self.value = value
    self.percentage = percentage
    self.center = center
    self.radius = radius
    self.startAngle = startAngle
    self.endAngle = endAngle
    self.colorIndex = colorIndex
  }
}

/// Horizontal track bar or milestone diamond inside a Mermaid Gantt layout.
public struct MermaidGanttBar: Sendable, Equatable {
  public let id: String
  public let title: String
  public let section: String
  public let rect: MermaidRect
  public let isMilestone: Bool
  public let isDone: Bool
  public let isActive: Bool
  public let isCritical: Bool
  public let colorIndex: Int

  public init(
    id: String,
    title: String,
    section: String,
    rect: MermaidRect,
    isMilestone: Bool = false,
    isDone: Bool = false,
    isActive: Bool = false,
    isCritical: Bool = false,
    colorIndex: Int = 0
  ) {
    self.id = id
    self.title = title
    self.section = section
    self.rect = rect
    self.isMilestone = isMilestone
    self.isDone = isDone
    self.isActive = isActive
    self.isCritical = isCritical
    self.colorIndex = colorIndex
  }
}

/// Vertical sequence diagram participant lifeline.
public struct MermaidLifeline: Sendable, Equatable {
  public let participantID: String
  public let x: Float
  public let topY: Float
  public let bottomY: Float

  public init(participantID: String, x: Float, topY: Float, bottomY: Float) {
    self.participantID = participantID
    self.x = x
    self.topY = topY
    self.bottomY = bottomY
  }
}

/// Positioned standalone text label (title, legend, axis tick, branch name, or section header).
public struct MermaidLayoutLabel: Sendable, Equatable {
  public let text: String
  public let position: SIMD2<Float>
  public let fontSize: Float
  public let isBold: Bool
  public let isMuted: Bool
  public let centered: Bool
  public let swatchColorIndex: Int?

  public init(
    text: String,
    position: SIMD2<Float>,
    fontSize: Float = 11.5,
    isBold: Bool = false,
    isMuted: Bool = false,
    centered: Bool = false,
    swatchColorIndex: Int? = nil
  ) {
    self.text = text
    self.position = position
    self.fontSize = fontSize
    self.isBold = isBold
    self.isMuted = isMuted
    self.centered = centered
    self.swatchColorIndex = swatchColorIndex
  }
}

/// Deterministic 2D scene geometry emitted by `MermaidLayout.layout(_:maxWidth:)`.
public struct MermaidScene: Sendable, Equatable {
  public let kind: MermaidDiagramKind
  public let title: String?
  public let width: Float
  public let height: Float
  public let nodes: [MermaidLayoutNode]
  public let edges: [MermaidLayoutEdge]
  public let groups: [MermaidLayoutGroup]
  public let slices: [MermaidPieSlice]
  public let bars: [MermaidGanttBar]
  public let lifelines: [MermaidLifeline]
  public let labels: [MermaidLayoutLabel]

  public init(
    kind: MermaidDiagramKind,
    title: String? = nil,
    width: Float,
    height: Float,
    nodes: [MermaidLayoutNode] = [],
    edges: [MermaidLayoutEdge] = [],
    groups: [MermaidLayoutGroup] = [],
    slices: [MermaidPieSlice] = [],
    bars: [MermaidGanttBar] = [],
    lifelines: [MermaidLifeline] = [],
    labels: [MermaidLayoutLabel] = []
  ) {
    self.kind = kind
    self.title = title
    self.width = width.isFinite ? max(width, 0) : 0
    self.height = height.isFinite ? max(height, 0) : 0
    self.nodes = nodes
    self.edges = edges
    self.groups = groups
    self.slices = slices
    self.bars = bars
    self.lifelines = lifelines
    self.labels = labels
  }

  /// `true` when the laid-out scene contains no renderable geometry.
  public var isEmpty: Bool {
    nodes.isEmpty && edges.isEmpty && slices.isEmpty && bars.isEmpty && labels.isEmpty
  }
}

/// Shared sizing and boundary intersection math for `MermaidLayout`.
internal enum MermaidLayoutGeometry {
  static func estimateNodeSize(for node: MermaidNode) -> SIMD2<Float> {
    switch node.shape {
    case .stateStart, .stateEnd:
      return SIMD2(24, 24)
    case .gitCommit:
      return SIMD2(26, 26)
    case .circle:
      let side = clamp(Float(node.label.count) * 7.2 + 26, min: 48, max: 112)
      return SIMD2(side, side)
    case .diamond:
      let w = clamp(Float(node.label.count) * 7.4 + 44, min: 86, max: 196)
      let h = clamp(w * 0.54, min: 50, max: 88)
      return SIMD2(w, h)
    case .classBox, .entityBox:
      let maxChars = max(node.label.count, node.members.map(\.count).max() ?? 0)
      let w = clamp(Float(maxChars) * 7.0 + 30, min: 116, max: 230)
      let headerH: Float = 30
      let membersH = node.members.isEmpty ? 12 : Float(node.members.count) * 16 + 14
      return SIMD2(w, headerH + membersH)
    case .participant:
      let w = clamp(Float(node.label.count) * 7.5 + 28, min: 86, max: 168)
      return SIMD2(w, 34)
    case .timelinePeriod:
      let w = clamp(Float(node.label.count) * 7.5 + 28, min: 88, max: 164)
      return SIMD2(w, 34)
    case .timelineEvent:
      let w = clamp(Float(node.label.count) * 6.8 + 22, min: 88, max: 164)
      return SIMD2(w, 30)
    default:
      let w = clamp(Float(node.label.count) * 7.4 + 32, min: 84, max: 210)
      let extraH: Float = node.members.isEmpty ? 0 : Float(node.members.count) * 15 + 8
      return SIMD2(w, 38 + extraH)
    }
  }

  static func center(of rect: MermaidRect) -> SIMD2<Float> {
    SIMD2(rect.x + rect.width * 0.5, rect.y + rect.height * 0.5)
  }

  static func boundaryAnchor(from rect: MermaidRect, toward target: SIMD2<Float>) -> SIMD2<Float> {
    let c = center(of: rect)
    let dx = target.x - c.x
    let dy = target.y - c.y
    let hw = max(rect.width * 0.5, 1)
    let hh = max(rect.height * 0.5, 1)
    if abs(dx) < 1e-4 && abs(dy) < 1e-4 {
      return SIMD2(c.x + hw, c.y)
    }
    let scaleX = abs(dx) > 1e-4 ? hw / abs(dx) : Float.greatestFiniteMagnitude
    let scaleY = abs(dy) > 1e-4 ? hh / abs(dy) : Float.greatestFiniteMagnitude
    let t = min(scaleX, scaleY)
    return SIMD2(c.x + dx * t, c.y + dy * t)
  }

  static func clamp(_ value: Float, min low: Float, max high: Float) -> Float {
    guard value.isFinite else { return low }
    return Swift.min(Swift.max(value, low), high)
  }

  static func safeMaxWidth(_ maxWidth: Float) -> Float {
    guard maxWidth.isFinite, maxWidth >= 180 else { return 720 }
    return min(maxWidth, 2_400)
  }
}
