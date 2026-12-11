private import SerenaCore

/// Bounded streaming-safe accumulator shared across all diagram parsers.
internal struct MermaidDiagramBuilder {
  var kind: MermaidDiagramKind
  var direction: MermaidDirection
  var title: String?
  var showData: Bool = false
  var nodes: [MermaidNode] = []
  var nodeIndexByID: [String: Int] = [:]
  var edges: [MermaidEdge] = []
  var subgraphs: [MermaidSubgraph] = []
  var notes: [MermaidSequenceNote] = []
  var pieItems: [MermaidPieItem] = []
  var ganttTasks: [MermaidGanttTask] = []
  var isComplete: Bool = true
  var wasTruncated: Bool = false

  init(kind: MermaidDiagramKind, direction: MermaidDirection = .topToBottom) {
    self.kind = kind
    self.direction = direction
  }

  @discardableResult
  mutating func upsertNode(
    id rawID: String,
    label: String? = nil,
    shape: MermaidNodeShape? = nil,
    subgraph: String? = nil,
    depth: Int? = nil
  ) -> String? {
    let id = rawID.trimmingASCIIWhitespace()
    guard !id.isEmpty else { return nil }
    if let existingIdx = nodeIndexByID[id] {
      if let label, !label.isEmpty, nodes[existingIdx].label == id || label != id {
        nodes[existingIdx].label = label
      }
      if let shape, nodes[existingIdx].shape == .rect || shape != .rect {
        nodes[existingIdx].shape = shape
      }
      if let subgraph, nodes[existingIdx].subgraph == nil {
        nodes[existingIdx].subgraph = subgraph
      }
      if let depth {
        nodes[existingIdx].depth = depth
      }
      return id
    }
    guard nodes.count < MermaidParser.maxNodes else {
      wasTruncated = true
      return nil
    }
    let cleanLabel = (label?.trimmingASCIIWhitespace()).flatMap { $0.isEmpty ? nil : $0 } ?? id
    let node = MermaidNode(
      id: id,
      label: cleanLabel,
      shape: shape ?? .rect,
      subgraph: subgraph,
      members: [],
      depth: depth ?? 0,
      order: nodes.count
    )
    nodeIndexByID[id] = nodes.count
    nodes.append(node)
    return id
  }

  mutating func appendMember(_ member: String, toNodeID id: String) {
    let trimmed = member.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty, let idx = nodeIndexByID[id] else { return }
    if nodes[idx].members.count < 24 {
      nodes[idx].members.append(trimmed)
    }
  }

  mutating func addEdge(
    from: String,
    to: String,
    label: String? = nil,
    style: MermaidEdgeStyle = .solid,
    hasArrow: Bool = true
  ) {
    guard edges.count < MermaidParser.maxEdges else {
      wasTruncated = true
      return
    }
    let cleanLabel = label?.trimmingASCIIWhitespace()
    let finalLabel = (cleanLabel?.isEmpty == true) ? nil : cleanLabel
    edges.append(
      MermaidEdge(from: from, to: to, label: finalLabel, style: style, hasArrow: hasArrow)
    )
  }

  func build() -> MermaidDiagram {
    let complete = isComplete && !wasTruncated && !isEmptyPayload
    return MermaidDiagram(
      kind: kind,
      direction: direction,
      title: title,
      showData: showData,
      nodes: nodes,
      edges: edges,
      subgraphs: subgraphs,
      notes: notes,
      pieItems: pieItems,
      ganttTasks: ganttTasks,
      isComplete: complete,
      wasTruncated: wasTruncated
    )
  }

  private var isEmptyPayload: Bool {
    nodes.isEmpty && edges.isEmpty && pieItems.isEmpty && ganttTasks.isEmpty && notes.isEmpty
  }
}

/// Pure-Swift, LLM token-streaming-safe Mermaid diagram parser supporting 10 diagram types.
///
/// Guarantees O(n) bounded work with hard node (`maxNodes`), edge (`maxEdges`), and line
/// (`maxLines`) caps so truncated prefixes and adversarial inputs never hang, throw, or OOM.
public enum MermaidParser {
  package static let maxNodes = 512
  package static let maxEdges = 1_024
  package static let maxLines = 4_096
  package static let maxLineBytes = 4_096
  package static let maxSubgraphDepth = 32

  /// Parses `source` into a valid `MermaidDiagram`, safely tolerating truncated or streaming input.
  public static func parse(_ source: String) -> MermaidDiagram {
    guard !source.isEmpty else {
      return MermaidDiagram(kind: .flowchart, isComplete: false)
    }
    let (rawLines, truncatedLines) = splitLinesBounded(source)
    var frontmatterTitle: String?
    var bodyStart = 0
    var headerInfo: (kind: MermaidDiagramKind, direction: MermaidDirection, rest: String)?

    while bodyStart < rawLines.count {
      let cleaned = stripComment(rawLines[bodyStart]).trimmingASCIIWhitespace()
      bodyStart += 1
      if cleaned.isEmpty || cleaned.hasPrefix("---") { continue }
      let lower = cleaned.lowercasedASCII()
      if lower.hasPrefix("title:") {
        let val = String(cleaned.dropFirst(6)).trimmingASCIIWhitespace()
        if !val.isEmpty { frontmatterTitle = val }
        continue
      }
      if let detected = detectHeader(cleaned) {
        headerInfo = detected
        break
      }
      return MermaidDiagram(
        kind: guessPartialKind(lower),
        title: frontmatterTitle,
        isComplete: false,
        wasTruncated: truncatedLines
      )
    }

    guard let header = headerInfo else {
      return MermaidDiagram(
        kind: .flowchart,
        title: frontmatterTitle,
        isComplete: false,
        wasTruncated: truncatedLines
      )
    }

    let bodyLines = Array(rawLines[bodyStart...])
    var builder = MermaidDiagramBuilder(kind: header.kind, direction: header.direction)
    builder.title = frontmatterTitle
    builder.wasTruncated = truncatedLines
    dispatchBody(header: header, lines: bodyLines, into: &builder)
    return builder.build()
  }

  private static func dispatchBody(
    header: (kind: MermaidDiagramKind, direction: MermaidDirection, rest: String),
    lines: [String],
    into builder: inout MermaidDiagramBuilder
  ) {
    switch header.kind {
    case .flowchart:
      parseFlowchart(lines: lines, into: &builder)
    case .sequence:
      parseSequence(lines: lines, into: &builder)
    case .state:
      parseState(lines: lines, into: &builder)
    case .classDiagram:
      parseClassDiagram(lines: lines, into: &builder)
    case .erDiagram:
      parseERDiagram(lines: lines, into: &builder)
    case .pie:
      parsePie(headerRest: header.rest, lines: lines, into: &builder)
    case .gantt:
      parseGantt(lines: lines, into: &builder)
    case .mindmap:
      parseMindmap(lines: lines, into: &builder)
    case .timeline:
      parseTimeline(lines: lines, into: &builder)
    case .gitGraph:
      parseGitGraph(lines: lines, into: &builder)
    }
  }

  private static func detectHeader(
    _ line: String
  ) -> (kind: MermaidDiagramKind, direction: MermaidDirection, rest: String)? {
    let parts = splitASCIIWhitespace(line)
    guard let first = parts.first else { return nil }
    let keyword = first.lowercasedASCII()
    let rest = String(line.dropFirst(first.count)).trimmingASCIIWhitespace()

    switch keyword {
    case "graph", "flowchart":
      let dir = parts.dropFirst().first.flatMap(MermaidDirection.parse) ?? .topToBottom
      return (.flowchart, dir, rest)
    case "sequencediagram":
      return (.sequence, .leftToRight, rest)
    case "statediagram", "statediagram-v2":
      return (.state, .topToBottom, rest)
    case "classdiagram":
      return (.classDiagram, .topToBottom, rest)
    case "erdiagram":
      return (.erDiagram, .leftToRight, rest)
    case "pie":
      return (.pie, .leftToRight, rest)
    case "gantt":
      return (.gantt, .leftToRight, rest)
    case "mindmap":
      return (.mindmap, .leftToRight, rest)
    case "timeline":
      return (.timeline, .leftToRight, rest)
    case "gitgraph":
      return (.gitGraph, .leftToRight, rest)
    default:
      if keyword.hasPrefix("gitgraph:") {
        return (.gitGraph, .leftToRight, rest)
      }
      return nil
    }
  }

  private static func guessPartialKind(_ lower: String) -> MermaidDiagramKind {
    if "sequencediagram".hasPrefix(lower) { return .sequence }
    if "statediagram-v2".hasPrefix(lower) { return .state }
    if "classdiagram".hasPrefix(lower) { return .classDiagram }
    if "erdiagram".hasPrefix(lower) { return .erDiagram }
    if "pie".hasPrefix(lower) { return .pie }
    if "gantt".hasPrefix(lower) { return .gantt }
    if "mindmap".hasPrefix(lower) { return .mindmap }
    if "timeline".hasPrefix(lower) { return .timeline }
    if "gitgraph".hasPrefix(lower) { return .gitGraph }
    return .flowchart
  }

  internal static func splitLinesBounded(_ source: String) -> (lines: [String], truncated: Bool) {
    var result: [String] = []
    result.reserveCapacity(min(64, maxLines))
    var start = source.startIndex
    let end = source.endIndex
    var index = start
    var lineBytes = 0
    var lineCutIndex: String.Index?
    var truncated = false

    while index < end {
      let ch = source[index]
      if ch == "\n" || ch == "\r" {
        result.append(String(source[start..<(lineCutIndex ?? index)]))
        if result.count >= maxLines {
          return (result, true)
        }
        let next = source.index(after: index)
        if ch == "\r" && next < end && source[next] == "\n" {
          index = source.index(after: next)
        } else {
          index = next
        }
        start = index
        lineBytes = 0
        lineCutIndex = nil
      } else {
        if lineCutIndex == nil {
          let nextBytes = lineBytes + ch.utf8.count
          if nextBytes > maxLineBytes {
            lineCutIndex = index
            truncated = true
          } else {
            lineBytes = nextBytes
          }
        }
        index = source.index(after: index)
      }
    }
    if start < end {
      result.append(String(source[start..<(lineCutIndex ?? end)]))
    }
    return (result, truncated)
  }

  internal static func stripComment(_ line: String) -> String {
    var inQuotes = false
    var prevPercent = false
    var idx = line.startIndex
    while idx < line.endIndex {
      let ch = line[idx]
      if ch == "\"" {
        inQuotes.toggle()
        prevPercent = false
      } else if !inQuotes && ch == "%" {
        if prevPercent {
          let cut = line.index(before: idx)
          return String(line[..<cut])
        }
        prevPercent = true
      } else {
        prevPercent = false
      }
      idx = line.index(after: idx)
    }
    return line
  }

  internal static func splitASCIIWhitespace(_ text: String) -> [String] {
    var tokens: [String] = []
    var currentStart: String.Index?
    var idx = text.startIndex
    while idx < text.endIndex {
      let ch = text[idx]
      let isSpace = ch == " " || ch == "\t" || ch == "\r" || ch == "\n"
      if isSpace {
        if let start = currentStart {
          tokens.append(String(text[start..<idx]))
          currentStart = nil
        }
      } else if currentStart == nil {
        currentStart = idx
      }
      idx = text.index(after: idx)
    }
    if let start = currentStart {
      tokens.append(String(text[start..<text.endIndex]))
    }
    return tokens
  }

  internal static func unquote(_ raw: String) -> String {
    let trimmed = raw.trimmingASCIIWhitespace()
    guard trimmed.count >= 2 else { return trimmed }
    if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
      || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'"))
    {
      return String(trimmed.dropFirst().dropLast())
    }
    return trimmed
  }

  internal static func firstRange(
    of needle: String,
    in haystack: String,
    caseInsensitiveASCII: Bool = false
  ) -> Range<String.Index>? {
    let nBytes = Array(needle.utf8)
    guard !nBytes.isEmpty else { return nil }
    let hView = haystack.utf8
    let nCount = nBytes.count
    guard hView.count >= nCount else { return nil }
    var start = hView.startIndex
    var remaining = hView.count
    while remaining >= nCount {
      var cursor = start
      var matched = true
      for i in 0..<nCount {
        var hb = hView[cursor]
        var nb = nBytes[i]
        if caseInsensitiveASCII {
          if hb >= 0x41 && hb <= 0x5A { hb += 32 }
          if nb >= 0x41 && nb <= 0x5A { nb += 32 }
        }
        if hb != nb {
          matched = false
          break
        }
        cursor = hView.index(after: cursor)
      }
      if matched {
        return start..<cursor
      }
      start = hView.index(after: start)
      remaining -= 1
    }
    return nil
  }

  internal static func hasUnbalancedDelimiters(_ line: String) -> Bool {
    var quoteCount = 0
    var square = 0
    var round = 0
    var curly = 0
    for ch in line {
      if ch == "\"" {
        quoteCount += 1
        continue
      }
      if quoteCount % 2 == 1 { continue }
      switch ch {
      case "[": square += 1
      case "]": square -= 1
      case "(": round += 1
      case ")": round -= 1
      case "{": curly += 1
      case "}": curly -= 1
      default: break
      }
    }
    return quoteCount % 2 != 0 || square != 0 || round != 0 || curly != 0
  }
}
