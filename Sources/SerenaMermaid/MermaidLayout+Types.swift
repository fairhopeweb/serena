/// Axis-aligned 2D rectangle in diagram points.
@frozen
package struct MermaidRect: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var x: Float
  package var y: Float
  package var width: Float
  package var height: Float

  package static let zero = MermaidRect(x: 0, y: 0, width: 0, height: 0)

  @inlinable
  package init(x: Float, y: Float, width: Float, height: Float) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
}

/// Positioned 2D node produced by `MermaidLayout`.
package struct MermaidLayoutNode: Sendable, Equatable {
  package let id: String
  package let label: String
  package let shape: MermaidNodeShape
  package let rect: MermaidRect
  package let members: [String]
  package let colorIndex: Int
  package let depth: Int

  package init(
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
package struct MermaidLayoutEdge: Sendable, Equatable {
  package let fromID: String
  package let toID: String
  package let points: [SIMD2<Float>]
  package let label: String?
  package let labelPosition: SIMD2<Float>?
  package let style: MermaidEdgeStyle
  package let hasArrow: Bool

  package init(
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
package struct MermaidLayoutGroup: Sendable, Equatable {
  package let id: String
  package let title: String
  package let rect: MermaidRect

  package init(id: String, title: String, rect: MermaidRect) {
    self.id = id
    self.title = title
    self.rect = rect
  }
}

/// Radial wedge geometry for a Mermaid pie chart slice.
package struct MermaidPieSlice: Sendable, Equatable {
  package let label: String
  package let value: Double
  package let percentage: Double
  package let center: SIMD2<Float>
  package let radius: Float
  package let startAngle: Float
  package let endAngle: Float
  package let colorIndex: Int

  package init(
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
package struct MermaidGanttBar: Sendable, Equatable {
  package let id: String
  package let title: String
  package let section: String
  package let rect: MermaidRect
  package let isMilestone: Bool
  package let isDone: Bool
  package let isActive: Bool
  package let isCritical: Bool
  package let colorIndex: Int

  package init(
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
package struct MermaidLifeline: Sendable, Equatable {
  package let participantID: String
  package let x: Float
  package let topY: Float
  package let bottomY: Float

  package init(participantID: String, x: Float, topY: Float, bottomY: Float) {
    self.participantID = participantID
    self.x = x
    self.topY = topY
    self.bottomY = bottomY
  }
}

/// Positioned standalone text label (title, legend, axis tick, branch name, or section header).
package struct MermaidLayoutLabel: Sendable, Equatable {
  package let text: String
  package let position: SIMD2<Float>
  package let fontSize: Float
  package let isBold: Bool
  package let isMuted: Bool
  package let centered: Bool
  package let swatchColorIndex: Int?

  package init(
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
package struct MermaidScene: Sendable, Equatable {
  package let kind: MermaidDiagramKind
  package let title: String?
  package let width: Float
  package let height: Float
  package let nodes: [MermaidLayoutNode]
  package let edges: [MermaidLayoutEdge]
  package let groups: [MermaidLayoutGroup]
  package let slices: [MermaidPieSlice]
  package let bars: [MermaidGanttBar]
  package let lifelines: [MermaidLifeline]
  package let labels: [MermaidLayoutLabel]

  package init(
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
  package var isEmpty: Bool {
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
