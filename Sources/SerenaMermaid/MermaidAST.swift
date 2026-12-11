private import SerenaCore

/// Supported Mermaid diagram types parsed and laid out by `SerenaMermaid`.
public enum MermaidDiagramKind: String, Sendable, Equatable, Hashable, CaseIterable {
  case flowchart
  case sequence
  case state
  case classDiagram
  case erDiagram
  case pie
  case gantt
  case mindmap
  case timeline
  case gitGraph

  /// Human-readable display label for accessibility and headers.
  public var displayName: String {
    switch self {
    case .flowchart: return "Flowchart"
    case .sequence: return "Sequence"
    case .state: return "State"
    case .classDiagram: return "Class"
    case .erDiagram: return "ER"
    case .pie: return "Pie"
    case .gantt: return "Gantt"
    case .mindmap: return "Mindmap"
    case .timeline: return "Timeline"
    case .gitGraph: return "Git Graph"
    }
  }
}

/// Primary flow axis for graph-based Mermaid diagrams.
public enum MermaidDirection: String, Sendable, Equatable, Hashable {
  case topToBottom = "TD"
  case bottomToTop = "BT"
  case leftToRight = "LR"
  case rightToLeft = "RL"

  internal static func parse(_ token: String) -> MermaidDirection? {
    switch token.lowercasedASCII() {
    case "td", "tb": return .topToBottom
    case "bt": return .bottomToTop
    case "lr": return .leftToRight
    case "rl": return .rightToLeft
    default: return nil
    }
  }
}

/// Visual shape of a parsed Mermaid node.
package enum MermaidNodeShape: String, Sendable, Equatable, Hashable {
  case rect
  case rounded
  case stadium
  case diamond
  case circle
  case hexagon
  case cylinder
  case stateStart
  case stateEnd
  case participant
  case classBox
  case entityBox
  case mindmapRoot
  case mindmapNode
  case timelinePeriod
  case timelineEvent
  case gitCommit
}

/// Stroke style for a parsed Mermaid edge.
package enum MermaidEdgeStyle: String, Sendable, Equatable, Hashable {
  case solid
  case dotted
  case thick
}

/// Parsed logical node inside a `MermaidDiagram`.
package struct MermaidNode: Sendable, Equatable {
  package let id: String
  package var label: String
  package var shape: MermaidNodeShape
  package var subgraph: String?
  package var members: [String]
  package var depth: Int
  package let order: Int

  package init(
    id: String,
    label: String,
    shape: MermaidNodeShape = .rect,
    subgraph: String? = nil,
    members: [String] = [],
    depth: Int = 0,
    order: Int = 0
  ) {
    self.id = id
    self.label = label
    self.shape = shape
    self.subgraph = subgraph
    self.members = members
    self.depth = depth
    self.order = order
  }
}

/// Parsed directed or undirected relationship connecting two nodes.
package struct MermaidEdge: Sendable, Equatable {
  package let from: String
  package let to: String
  package let label: String?
  package let style: MermaidEdgeStyle
  package let hasArrow: Bool

  package init(
    from: String,
    to: String,
    label: String? = nil,
    style: MermaidEdgeStyle = .solid,
    hasArrow: Bool = true
  ) {
    self.from = from
    self.to = to
    self.label = label
    self.style = style
    self.hasArrow = hasArrow
  }
}

/// Parsed subgraph container grouping a subset of flowchart nodes.
package struct MermaidSubgraph: Sendable, Equatable {
  package let id: String
  package let title: String
  package var nodeIDs: [String]

  package init(id: String, title: String, nodeIDs: [String] = []) {
    self.id = id
    self.title = title
    self.nodeIDs = nodeIDs
  }
}

/// Parsed sequence diagram annotation anchored to one or more participants.
package struct MermaidSequenceNote: Sendable, Equatable {
  package let participantIDs: [String]
  package let text: String
  package let afterMessageIndex: Int

  package init(participantIDs: [String], text: String, afterMessageIndex: Int) {
    self.participantIDs = participantIDs
    self.text = text
    self.afterMessageIndex = afterMessageIndex
  }
}

/// Parsed slice inside a Mermaid pie chart.
package struct MermaidPieItem: Sendable, Equatable {
  package let label: String
  package let value: Double

  package init(label: String, value: Double) {
    self.label = label
    self.value = value
  }
}

/// Parsed task bar or milestone inside a Mermaid Gantt chart.
package struct MermaidGanttTask: Sendable, Equatable {
  package let id: String
  package let title: String
  package let section: String
  package let startDay: Double
  package let durationDays: Double
  package let isMilestone: Bool
  package let isDone: Bool
  package let isActive: Bool
  package let isCritical: Bool

  package init(
    id: String,
    title: String,
    section: String,
    startDay: Double,
    durationDays: Double,
    isMilestone: Bool = false,
    isDone: Bool = false,
    isActive: Bool = false,
    isCritical: Bool = false
  ) {
    self.id = id
    self.title = title
    self.section = section
    self.startDay = startDay
    self.durationDays = durationDays
    self.isMilestone = isMilestone
    self.isDone = isDone
    self.isActive = isActive
    self.isCritical = isCritical
  }
}

/// Parsed streaming-safe Mermaid diagram representation produced by `MermaidParser.parse(_:)`.
public struct MermaidDiagram: Sendable, Equatable {
  public let kind: MermaidDiagramKind
  public let direction: MermaidDirection
  public let title: String?
  package let showData: Bool
  package let nodes: [MermaidNode]
  package let edges: [MermaidEdge]
  package let subgraphs: [MermaidSubgraph]
  package let notes: [MermaidSequenceNote]
  package let pieItems: [MermaidPieItem]
  package let ganttTasks: [MermaidGanttTask]
  public let isComplete: Bool
  public let wasTruncated: Bool

  package init(
    kind: MermaidDiagramKind,
    direction: MermaidDirection = .topToBottom,
    title: String? = nil,
    showData: Bool = false,
    nodes: [MermaidNode] = [],
    edges: [MermaidEdge] = [],
    subgraphs: [MermaidSubgraph] = [],
    notes: [MermaidSequenceNote] = [],
    pieItems: [MermaidPieItem] = [],
    ganttTasks: [MermaidGanttTask] = [],
    isComplete: Bool = true,
    wasTruncated: Bool = false
  ) {
    self.kind = kind
    self.direction = direction
    self.title = title
    self.showData = showData
    self.nodes = nodes
    self.edges = edges
    self.subgraphs = subgraphs
    self.notes = notes
    self.pieItems = pieItems
    self.ganttTasks = ganttTasks
    self.isComplete = isComplete
    self.wasTruncated = wasTruncated
  }

  /// `true` when no renderable diagram elements were extracted from the source text.
  public var isEmpty: Bool {
    nodes.isEmpty && edges.isEmpty && pieItems.isEmpty && ganttTasks.isEmpty && notes.isEmpty
  }
}
