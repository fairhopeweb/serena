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
public enum MermaidNodeShape: String, Sendable, Equatable, Hashable {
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
public enum MermaidEdgeStyle: String, Sendable, Equatable, Hashable {
  case solid
  case dotted
  case thick
}

/// Parsed logical node inside a `MermaidDiagram`.
public struct MermaidNode: Sendable, Equatable {
  public let id: String
  public var label: String
  public var shape: MermaidNodeShape
  public var subgraph: String?
  public var members: [String]
  public var depth: Int
  public let order: Int

  public init(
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
public struct MermaidEdge: Sendable, Equatable {
  public let from: String
  public let to: String
  public let label: String?
  public let style: MermaidEdgeStyle
  public let hasArrow: Bool

  public init(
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
public struct MermaidSubgraph: Sendable, Equatable {
  public let id: String
  public let title: String
  public var nodeIDs: [String]

  public init(id: String, title: String, nodeIDs: [String] = []) {
    self.id = id
    self.title = title
    self.nodeIDs = nodeIDs
  }
}

/// Parsed sequence diagram annotation anchored to one or more participants.
public struct MermaidSequenceNote: Sendable, Equatable {
  public let participantIDs: [String]
  public let text: String
  public let afterMessageIndex: Int

  public init(participantIDs: [String], text: String, afterMessageIndex: Int) {
    self.participantIDs = participantIDs
    self.text = text
    self.afterMessageIndex = afterMessageIndex
  }
}

/// Parsed slice inside a Mermaid pie chart.
public struct MermaidPieItem: Sendable, Equatable {
  public let label: String
  public let value: Double

  public init(label: String, value: Double) {
    self.label = label
    self.value = value
  }
}

/// Parsed task bar or milestone inside a Mermaid Gantt chart.
public struct MermaidGanttTask: Sendable, Equatable {
  public let id: String
  public let title: String
  public let section: String
  public let startDay: Double
  public let durationDays: Double
  public let isMilestone: Bool
  public let isDone: Bool
  public let isActive: Bool
  public let isCritical: Bool

  public init(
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
  public let showData: Bool
  public let nodes: [MermaidNode]
  public let edges: [MermaidEdge]
  public let subgraphs: [MermaidSubgraph]
  public let notes: [MermaidSequenceNote]
  public let pieItems: [MermaidPieItem]
  public let ganttTasks: [MermaidGanttTask]
  public let isComplete: Bool
  public let wasTruncated: Bool

  public init(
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
