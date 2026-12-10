private import SerenaCore

extension MermaidParser {
  // MARK: - Flowchart

  internal static func parseFlowchart(lines: [String], into builder: inout MermaidDiagramBuilder) {
    var subgraphStack: [Int] = []
    for rawLine in lines {
      let line = stripComment(rawLine).trimmingASCIIWhitespace()
      if line.isEmpty { continue }
      for stmt in splitStatements(line) {
        let trimmed = stmt.trimmingASCIIWhitespace()
        if trimmed.isEmpty { continue }
        let lower = trimmed.lowercasedASCII()
        if lower == "end" {
          if !subgraphStack.isEmpty { _ = subgraphStack.popLast() }
          continue
        }
        if lower.hasPrefix("subgraph ") || lower == "subgraph" {
          pushSubgraph(trimmed, stack: &subgraphStack, into: &builder)
          continue
        }
        if lower.hasPrefix("direction ") {
          let dirToken = String(trimmed.dropFirst(10)).trimmingASCIIWhitespace()
          if let dir = MermaidDirection.parse(dirToken) {
            builder.direction = dir
          }
          continue
        }
        if isFlowchartDirective(lower) { continue }
        let activeSubgraph = subgraphStack.last.map { builder.subgraphs[$0].id }
        parseFlowchartStatement(
          trimmed,
          subgraphIndex: subgraphStack.last,
          subgraphID: activeSubgraph,
          into: &builder
        )
      }
    }
    if !subgraphStack.isEmpty {
      builder.isComplete = false
    }
  }

  private static func pushSubgraph(
    _ line: String,
    stack: inout [Int],
    into builder: inout MermaidDiagramBuilder
  ) {
    guard builder.subgraphs.count < maxNodes, stack.count < maxSubgraphDepth else {
      builder.wasTruncated = true
      return
    }
    let rest = String(line.dropFirst(min(line.count, 8))).trimmingASCIIWhitespace()
    let id: String
    let title: String
    if let bracketOpen = rest.firstIndex(of: "["), let bracketClose = rest.lastIndex(of: "]"),
      bracketOpen < bracketClose
    {
      id = String(rest[..<bracketOpen]).trimmingASCIIWhitespace()
      title = unquote(String(rest[rest.index(after: bracketOpen)..<bracketClose]))
    } else if rest.isEmpty {
      id = "subgraph_\(builder.subgraphs.count)"
      title = "Subgraph"
    } else {
      let unquoted = unquote(rest)
      id = unquoted
      title = unquoted
    }
    let cleanID = id.isEmpty ? "subgraph_\(builder.subgraphs.count)" : id
    stack.append(builder.subgraphs.count)
    builder.subgraphs.append(MermaidSubgraph(id: cleanID, title: title.isEmpty ? cleanID : title))
  }

  private static func isFlowchartDirective(_ lower: String) -> Bool {
    lower.hasPrefix("style ") || lower.hasPrefix("classdef ") || lower.hasPrefix("class ")
      || lower.hasPrefix("click ") || lower.hasPrefix("linkstyle ") || lower.hasPrefix("acc")
  }

  private static func parseFlowchartStatement(
    _ statement: String,
    subgraphIndex: Int?,
    subgraphID: String?,
    into builder: inout MermaidDiagramBuilder
  ) {
    if hasUnbalancedDelimiters(statement) {
      builder.isComplete = false
    }
    let segments = tokenizeFlowchartEdges(statement)
    if segments.edges.isEmpty {
      for spec in splitAmpersandNodes(statement) {
        registerFlowNode(spec, subgraphIndex: subgraphIndex, subgraphID: subgraphID, into: &builder)
      }
      return
    }
    var prevIDs: [String] = []
    for (idx, chunk) in segments.nodeChunks.enumerated() {
      var currentIDs: [String] = []
      for spec in splitAmpersandNodes(chunk) {
        if let id = registerFlowNode(
          spec,
          subgraphIndex: subgraphIndex,
          subgraphID: subgraphID,
          into: &builder
        ) {
          currentIDs.append(id)
        }
      }
      if idx > 0 {
        let edgeInfo = segments.edges[idx - 1]
        if currentIDs.isEmpty {
          builder.isComplete = false
        } else {
          for src in prevIDs {
            for dst in currentIDs {
              builder.addEdge(
                from: src,
                to: dst,
                label: edgeInfo.label,
                style: edgeInfo.style,
                hasArrow: edgeInfo.hasArrow
              )
            }
          }
        }
      }
      prevIDs = currentIDs
    }
  }
}

extension MermaidParser {
  // MARK: - Flowchart Tokenization Helpers

  private struct FlowEdgeToken {
    var style: MermaidEdgeStyle
    var hasArrow: Bool
    var label: String?
  }

  private static func tokenizeFlowchartEdges(
    _ text: String
  ) -> (nodeChunks: [String], edges: [FlowEdgeToken]) {
    let chars = Array(text)
    var nodeChunks: [String] = []
    var edges: [FlowEdgeToken] = []
    var chunkStart = 0
    var i = 0
    var depth = 0
    var inQuotes = false

    while i < chars.count {
      let c = chars[i]
      if c == "\"" {
        inQuotes.toggle()
        i += 1
        continue
      }
      if !inQuotes {
        if c == "[" || c == "(" || c == "{" { depth += 1 }
        if c == "]" || c == ")" || c == "}" { depth = max(0, depth - 1) }
        if depth == 0, let matched = matchFlowchartArrow(chars, at: i) {
          nodeChunks.append(String(chars[chunkStart..<i]).trimmingASCIIWhitespace())
          var nextIdx = matched.nextIndex
          var label = matched.label
          if label == nil, let pipe = readPipeLabel(chars, from: nextIdx) {
            label = pipe.label
            nextIdx = pipe.nextIndex
          }
          edges.append(
            FlowEdgeToken(style: matched.style, hasArrow: matched.hasArrow, label: label))
          chunkStart = nextIdx
          i = nextIdx
          continue
        }
      }
      i += 1
    }
    if !edges.isEmpty {
      nodeChunks.append(String(chars[chunkStart..<chars.count]).trimmingASCIIWhitespace())
    }
    return (nodeChunks, edges)
  }

  private static func matchFlowchartArrow(
    _ chars: [Character],
    at index: Int
  ) -> (style: MermaidEdgeStyle, hasArrow: Bool, label: String?, nextIndex: Int)? {
    let rem = chars.count - index
    guard rem >= 2 else { return nil }
    if chars[index] == "-" && chars[index + 1] == "." {
      return matchDottedArrow(chars, at: index)
    }
    if chars[index] == "=" && chars[index + 1] == "=" {
      var j = index + 2
      while j < chars.count && chars[j] == "=" { j += 1 }
      if j < chars.count && chars[j] == ">" { return (.thick, true, nil, j + 1) }
      if j - index >= 3 { return (.thick, false, nil, j) }
    }
    if chars[index] == "-" {
      if chars[index + 1] == ">" { return (.solid, true, nil, index + 2) }
      if chars[index + 1] == "-" {
        var j = index + 2
        while j < chars.count && chars[j] == "-" { j += 1 }
        if j < chars.count && chars[j] == ">" { return (.solid, true, nil, j + 1) }
        if j - index >= 3 { return (.solid, false, nil, j) }
        if j < chars.count && chars[j] == " ",
          let endArrow = findInlineLabelArrowEnd(chars, from: j + 1)
        {
          return (.solid, endArrow.hasArrow, endArrow.label, endArrow.nextIndex)
        }
      }
    }
    return nil
  }

  private static let maxArrowLookahead = 256

  private static func matchDottedArrow(
    _ chars: [Character],
    at index: Int
  ) -> (style: MermaidEdgeStyle, hasArrow: Bool, label: String?, nextIndex: Int)? {
    let rem = chars.count - index
    if rem >= 4 && chars[index + 2] == "-" && chars[index + 3] == ">" {
      return (.dotted, true, nil, index + 4)
    }
    if rem >= 3 && chars[index + 2] == "-" {
      return (.dotted, false, nil, index + 3)
    }
    var j = index + 2
    let limit = min(chars.count, j + maxArrowLookahead)
    while j < limit && chars[j] != "-" && chars[j] != ">" && chars[j] != "." {
      j += 1
    }
    if j < limit && j + 1 < chars.count && chars[j] == "." && chars[j + 1] == "-" {
      let lbl = String(chars[(index + 2)..<j]).trimmingASCIIWhitespace()
      let clean = lbl.isEmpty ? nil : lbl
      if j + 2 < chars.count && chars[j + 2] == ">" {
        return (.dotted, true, clean, j + 3)
      }
      return (.dotted, false, clean, j + 2)
    }
    return nil
  }

  private static func findInlineLabelArrowEnd(
    _ chars: [Character],
    from start: Int
  ) -> (label: String?, hasArrow: Bool, nextIndex: Int)? {
    var i = start
    let limit = min(chars.count, start + maxArrowLookahead)
    while i + 2 < limit {
      if chars[i] == "-" && chars[i + 1] == "-" && chars[i + 2] == ">" {
        let lbl = String(chars[start..<i]).trimmingASCIIWhitespace()
        return (lbl.isEmpty ? nil : lbl, true, i + 3)
      }
      if chars[i] == "-" && chars[i + 1] == "-" && chars[i + 2] == "-" {
        let lbl = String(chars[start..<i]).trimmingASCIIWhitespace()
        return (lbl.isEmpty ? nil : lbl, false, i + 3)
      }
      i += 1
    }
    return nil
  }

  private static func readPipeLabel(
    _ chars: [Character],
    from index: Int
  ) -> (label: String?, nextIndex: Int)? {
    var i = index
    while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
    guard i < chars.count && chars[i] == "|" else { return nil }
    var j = i + 1
    let limit = min(chars.count, j + maxArrowLookahead)
    while j < limit && chars[j] != "|" { j += 1 }
    guard j < limit else { return nil }
    let text = unquote(String(chars[(i + 1)..<j]))
    return (text.isEmpty ? nil : text, j + 1)
  }

  @discardableResult
  private static func registerFlowNode(
    _ rawSpec: String,
    subgraphIndex: Int?,
    subgraphID: String?,
    into builder: inout MermaidDiagramBuilder
  ) -> String? {
    let trimmed = rawSpec.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else { return nil }
    let parsed = parseNodeSpec(trimmed)
    guard
      let id = builder.upsertNode(
        id: parsed.id,
        label: parsed.label,
        shape: parsed.shape,
        subgraph: subgraphID
      )
    else { return nil }
    if let sgIdx = subgraphIndex, !builder.subgraphs[sgIdx].nodeIDs.contains(id) {
      builder.subgraphs[sgIdx].nodeIDs.append(id)
    }
    return id
  }

  internal static func parseNodeSpec(
    _ spec: String
  ) -> (id: String, label: String?, shape: MermaidNodeShape) {
    let stripped = stripClassSuffix(spec)
    guard let openIdx = stripped.firstIndex(where: { $0 == "[" || $0 == "(" || $0 == "{" }) else {
      return (stripped, nil, .rect)
    }
    let id = String(stripped[..<openIdx]).trimmingASCIIWhitespace()
    let rest = String(stripped[openIdx...]).trimmingASCIIWhitespace()
    let pairs: [(open: String, close: String, shape: MermaidNodeShape)] = [
      ("([", "])", .stadium),
      ("((", "))", .circle),
      ("{{", "}}", .hexagon),
      ("[(", ")]", .cylinder),
      ("[", "]", .rect),
      ("(", ")", .rounded),
      ("{", "}", .diamond),
    ]
    for pair in pairs {
      if rest.hasPrefix(pair.open) {
        var inner = String(rest.dropFirst(pair.open.count))
        if inner.hasSuffix(pair.close) {
          inner = String(inner.dropLast(pair.close.count))
        }
        let clean = unquote(inner)
        let nodeID = id.isEmpty ? clean : id
        return (nodeID, clean.isEmpty ? nil : clean, pair.shape)
      }
    }
    return (id.isEmpty ? stripped : id, nil, .rect)
  }

  private static func stripClassSuffix(_ spec: String) -> String {
    guard let range = firstRange(of: ":::", in: spec) else { return spec }
    return String(spec[..<range.lowerBound]).trimmingASCIIWhitespace()
  }

  private static func splitAmpersandNodes(_ text: String) -> [String] {
    var result: [String] = []
    var current = ""
    var depth = 0
    var inQuotes = false
    for ch in text {
      if ch == "\"" { inQuotes.toggle() }
      if !inQuotes {
        if ch == "[" || ch == "(" || ch == "{" { depth += 1 }
        if ch == "]" || ch == ")" || ch == "}" { depth = max(0, depth - 1) }
        if ch == "&" && depth == 0 {
          result.append(current)
          current = ""
          continue
        }
      }
      current.append(ch)
    }
    result.append(current)
    return result
  }

  private static func splitStatements(_ line: String) -> [String] {
    var result: [String] = []
    var current = ""
    var inQuotes = false
    for ch in line {
      if ch == "\"" { inQuotes.toggle() }
      if ch == ";" && !inQuotes {
        result.append(current)
        current = ""
      } else {
        current.append(ch)
      }
    }
    result.append(current)
    return result
  }
}
