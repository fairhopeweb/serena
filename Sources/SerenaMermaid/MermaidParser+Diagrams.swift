private import SerenaCore

extension MermaidParser {
  // MARK: - Sequence Diagram

  internal static func parseSequence(lines: [String], into builder: inout MermaidDiagramBuilder) {
    var openBlocks = 0
    for rawLine in lines {
      let line = stripComment(rawLine).trimmingASCIIWhitespace()
      if line.isEmpty { continue }
      let lower = line.lowercasedASCII()
      if lower == "autonumber" || lower.hasPrefix("activate ") || lower.hasPrefix("deactivate ") {
        continue
      }
      if lower.hasPrefix("loop ") || lower.hasPrefix("alt ") || lower.hasPrefix("opt ")
        || lower.hasPrefix("par ") || lower.hasPrefix("rect ") || lower.hasPrefix("critical ")
      {
        openBlocks += 1
        continue
      }
      if lower == "else" || lower.hasPrefix("else ") || lower.hasPrefix("and ") {
        continue
      }
      if lower == "end" {
        openBlocks = max(0, openBlocks - 1)
        continue
      }
      if lower.hasPrefix("title ") || lower.hasPrefix("title:") {
        let value = String(line.dropFirst(6)).trimmingASCIIWhitespace()
        if !value.isEmpty { builder.title = value }
        continue
      }
      if lower.hasPrefix("participant ") || lower.hasPrefix("actor ") {
        parseSequenceParticipant(line, into: &builder)
        continue
      }
      if lower.hasPrefix("note ") {
        parseSequenceNote(line, into: &builder)
        continue
      }
      if !parseSequenceMessage(line, into: &builder) {
        if line.contains("-") || line.contains(">") {
          builder.isComplete = false
        }
      }
    }
    if openBlocks > 0 {
      builder.isComplete = false
    }
  }

  private static func parseSequenceParticipant(
    _ line: String,
    into builder: inout MermaidDiagramBuilder
  ) {
    let tokens = splitASCIIWhitespace(line)
    guard tokens.count >= 2 else {
      builder.isComplete = false
      return
    }
    let rest = String(line.dropFirst(tokens[0].count)).trimmingASCIIWhitespace()
    if let asRange = firstRange(of: " as ", in: rest) {
      let id = String(rest[..<asRange.lowerBound]).trimmingASCIIWhitespace()
      let alias = unquote(String(rest[asRange.upperBound...]))
      builder.upsertNode(id: id, label: alias, shape: .participant)
    } else {
      let id = unquote(rest)
      builder.upsertNode(id: id, label: id, shape: .participant)
    }
  }

  private static func parseSequenceNote(_ line: String, into builder: inout MermaidDiagramBuilder) {
    guard let colon = line.firstIndex(of: ":") else {
      builder.isComplete = false
      return
    }
    let header = String(line[..<colon]).trimmingASCIIWhitespace()
    let text = String(line[line.index(after: colon)...]).trimmingASCIIWhitespace()
    let targetsRaw: String
    if let range = firstRange(of: " of ", in: header, caseInsensitiveASCII: true) {
      targetsRaw = String(header[range.upperBound...])
    } else if let range = firstRange(of: " over ", in: header, caseInsensitiveASCII: true) {
      targetsRaw = String(header[range.upperBound...])
    } else {
      return
    }
    var ids: [String] = []
    for part in targetsRaw.split(separator: ",") {
      let clean = String(part).trimmingASCIIWhitespace()
      if let id = builder.upsertNode(id: clean, label: clean, shape: .participant) {
        ids.append(id)
      }
    }
    guard !ids.isEmpty, !text.isEmpty else {
      builder.isComplete = false
      return
    }
    guard builder.notes.count < maxEdges else {
      builder.wasTruncated = true
      return
    }
    builder.notes.append(
      MermaidSequenceNote(
        participantIDs: ids,
        text: text,
        afterMessageIndex: builder.edges.count
      )
    )
  }

  private static func parseSequenceMessage(
    _ line: String,
    into builder: inout MermaidDiagramBuilder
  ) -> Bool {
    let arrows: [(token: String, style: MermaidEdgeStyle, hasArrow: Bool)] = [
      ("-->>+", .dotted, true), ("-->>-", .dotted, true), ("-->>", .dotted, true),
      ("->>+", .solid, true), ("->>-", .solid, true), ("->>", .solid, true),
      ("-->+", .dotted, true), ("-->-", .dotted, true), ("-->", .dotted, true),
      ("->+", .solid, true), ("->-", .solid, true), ("->", .solid, true),
      ("--x", .dotted, true), ("-x", .solid, true),
      ("--)", .dotted, true), ("-)", .solid, true),
    ]
    for candidate in arrows {
      guard let range = firstRange(of: candidate.token, in: line) else { continue }
      let fromRaw = String(line[..<range.lowerBound]).trimmingASCIIWhitespace()
      let rhs = String(line[range.upperBound...]).trimmingASCIIWhitespace()
      let toRaw: String
      let label: String?
      if let colon = rhs.firstIndex(of: ":") {
        toRaw = String(rhs[..<colon]).trimmingASCIIWhitespace()
        let msg = String(rhs[rhs.index(after: colon)...]).trimmingASCIIWhitespace()
        label = msg.isEmpty ? nil : msg
      } else {
        toRaw = rhs
        label = nil
      }
      guard !fromRaw.isEmpty, !toRaw.isEmpty else {
        builder.isComplete = false
        return true
      }
      guard let fromID = builder.upsertNode(id: fromRaw, label: fromRaw, shape: .participant),
        let toID = builder.upsertNode(id: toRaw, label: toRaw, shape: .participant)
      else { return true }
      builder.addEdge(
        from: fromID,
        to: toID,
        label: label,
        style: candidate.style,
        hasArrow: candidate.hasArrow
      )
      return true
    }
    return false
  }
}

extension MermaidParser {
  // MARK: - State Diagram

  internal static func parseState(lines: [String], into builder: inout MermaidDiagramBuilder) {
    var openBraces = 0
    var startCount = 0
    var endCount = 0

    for rawLine in lines {
      let line = stripComment(rawLine).trimmingASCIIWhitespace()
      if line.isEmpty { continue }
      let lower = line.lowercasedASCII()
      if line == "}" {
        openBraces = max(0, openBraces - 1)
        continue
      }
      if lower.hasPrefix("direction ") {
        if let dir = MermaidDirection.parse(String(line.dropFirst(10)).trimmingASCIIWhitespace()) {
          builder.direction = dir
        }
        continue
      }
      if lower.hasPrefix("note ") { continue }
      if lower.hasPrefix("state ") {
        if line.hasSuffix("{") { openBraces += 1 }
        parseStateDeclaration(line, into: &builder)
        continue
      }
      if let arrowRange = firstRange(of: "-->", in: line) {
        parseStateTransition(
          line,
          arrowRange: arrowRange,
          startCount: &startCount,
          endCount: &endCount,
          into: &builder
        )
        continue
      }
      if let colon = line.firstIndex(of: ":") {
        let id = String(line[..<colon]).trimmingASCIIWhitespace()
        let desc = String(line[line.index(after: colon)...]).trimmingASCIIWhitespace()
        if !id.isEmpty, id != "[*]" {
          builder.upsertNode(id: id, label: id, shape: .rounded)
          if !desc.isEmpty { builder.appendMember(desc, toNodeID: id) }
        }
      } else if line.contains("-") || line.contains("[") {
        builder.isComplete = false
      }
    }
    if openBraces > 0 { builder.isComplete = false }
  }

  private static func parseStateDeclaration(
    _ line: String,
    into builder: inout MermaidDiagramBuilder
  ) {
    var rest = String(line.dropFirst(6)).trimmingASCIIWhitespace()
    if rest.hasSuffix("{") {
      rest = String(rest.dropLast()).trimmingASCIIWhitespace()
    }
    if let asRange = firstRange(of: " as ", in: rest) {
      let label = unquote(String(rest[..<asRange.lowerBound]))
      let id = String(rest[asRange.upperBound...]).trimmingASCIIWhitespace()
      builder.upsertNode(id: id, label: label, shape: .rounded)
    } else {
      let id = unquote(rest)
      builder.upsertNode(id: id, label: id, shape: .rounded)
    }
  }

  private static func parseStateTransition(
    _ line: String,
    arrowRange: Range<String.Index>,
    startCount: inout Int,
    endCount: inout Int,
    into builder: inout MermaidDiagramBuilder
  ) {
    let fromRaw = String(line[..<arrowRange.lowerBound]).trimmingASCIIWhitespace()
    let rhs = String(line[arrowRange.upperBound...]).trimmingASCIIWhitespace()
    let toRaw: String
    let label: String?
    if let colon = rhs.firstIndex(of: ":") {
      toRaw = String(rhs[..<colon]).trimmingASCIIWhitespace()
      let lbl = String(rhs[rhs.index(after: colon)...]).trimmingASCIIWhitespace()
      label = lbl.isEmpty ? nil : lbl
    } else {
      toRaw = rhs
      label = nil
    }
    guard !fromRaw.isEmpty, !toRaw.isEmpty else {
      builder.isComplete = false
      return
    }
    let fromID: String?
    if fromRaw == "[*]" {
      startCount += 1
      let sid = "__start_\(startCount)"
      fromID = builder.upsertNode(id: sid, label: "", shape: .stateStart)
    } else {
      fromID = builder.upsertNode(id: fromRaw, label: fromRaw, shape: .rounded)
    }
    let toID: String?
    if toRaw == "[*]" {
      endCount += 1
      let eid = "__end_\(endCount)"
      toID = builder.upsertNode(id: eid, label: "", shape: .stateEnd)
    } else {
      toID = builder.upsertNode(id: toRaw, label: toRaw, shape: .rounded)
    }
    if let fromID, let toID {
      builder.addEdge(from: fromID, to: toID, label: label, style: .solid, hasArrow: true)
    }
  }
}

extension MermaidParser {
  // MARK: - Class Diagram

  internal static func parseClassDiagram(
    lines: [String],
    into builder: inout MermaidDiagramBuilder
  ) {
    var activeClass: String?
    for rawLine in lines {
      let line = stripComment(rawLine).trimmingASCIIWhitespace()
      if line.isEmpty { continue }
      let lower = line.lowercasedASCII()
      if lower.hasPrefix("direction ") {
        if let dir = MermaidDirection.parse(String(line.dropFirst(10)).trimmingASCIIWhitespace()) {
          builder.direction = dir
        }
        continue
      }
      if let cls = activeClass {
        if line == "}" {
          activeClass = nil
        } else {
          builder.appendMember(line, toNodeID: cls)
        }
        continue
      }
      if lower.hasPrefix("class ") {
        activeClass = parseClassHeader(line, into: &builder)
        continue
      }
      if parseClassRelation(line, into: &builder) {
        continue
      }
      if let colon = line.firstIndex(of: ":") {
        let cls = String(line[..<colon]).trimmingASCIIWhitespace()
        let member = String(line[line.index(after: colon)...]).trimmingASCIIWhitespace()
        if let id = builder.upsertNode(id: cls, label: cls, shape: .classBox), !member.isEmpty {
          builder.appendMember(member, toNodeID: id)
        }
      }
    }
    if activeClass != nil { builder.isComplete = false }
  }

  private static func parseClassHeader(
    _ line: String,
    into builder: inout MermaidDiagramBuilder
  ) -> String? {
    var rest = String(line.dropFirst(6)).trimmingASCIIWhitespace()
    let opensBlock = rest.hasSuffix("{")
    if opensBlock {
      rest = String(rest.dropLast()).trimmingASCIIWhitespace()
    }
    let name = splitASCIIWhitespace(rest).first ?? rest
    guard let id = builder.upsertNode(id: name, label: name, shape: .classBox) else {
      return nil
    }
    return opensBlock ? id : nil
  }

  private static func parseClassRelation(
    _ line: String,
    into builder: inout MermaidDiagramBuilder
  ) -> Bool {
    let ops: [(token: String, style: MermaidEdgeStyle, hasArrow: Bool)] = [
      ("<|--", .solid, true), ("--|>", .solid, true),
      ("<|..", .dotted, true), ("..|>", .dotted, true),
      ("*--", .solid, true), ("--*", .solid, true),
      ("o--", .solid, true), ("--o", .solid, true),
      ("<--", .solid, true), ("-->", .solid, true),
      ("<..", .dotted, true), ("..>", .dotted, true),
      ("--", .solid, false), ("..", .dotted, false),
    ]
    for op in ops {
      guard let range = firstRange(of: op.token, in: line) else { continue }
      let lhsRaw = String(line[..<range.lowerBound]).trimmingASCIIWhitespace()
      var rhsRaw = String(line[range.upperBound...]).trimmingASCIIWhitespace()
      var label: String?
      if let colon = rhsRaw.firstIndex(of: ":") {
        label = String(rhsRaw[rhsRaw.index(after: colon)...]).trimmingASCIIWhitespace()
        rhsRaw = String(rhsRaw[..<colon]).trimmingASCIIWhitespace()
      }
      let fromName = extractClassEndpoint(lhsRaw, fromRight: false)
      let toName = extractClassEndpoint(rhsRaw, fromRight: true)
      guard !fromName.isEmpty, !toName.isEmpty else {
        builder.isComplete = false
        return true
      }
      if let fromID = builder.upsertNode(id: fromName, label: fromName, shape: .classBox),
        let toID = builder.upsertNode(id: toName, label: toName, shape: .classBox)
      {
        builder.addEdge(
          from: fromID,
          to: toID,
          label: label,
          style: op.style,
          hasArrow: op.hasArrow
        )
      }
      return true
    }
    return false
  }

  private static func extractClassEndpoint(_ text: String, fromRight: Bool) -> String {
    let tokens = splitASCIIWhitespace(text).filter { !$0.hasPrefix("\"") }
    guard let chosen = fromRight ? tokens.last : tokens.first else { return "" }
    return unquote(chosen)
  }
}

extension MermaidParser {
  // MARK: - ER Diagram

  internal static func parseERDiagram(lines: [String], into builder: inout MermaidDiagramBuilder) {
    var activeEntity: String?
    for rawLine in lines {
      let line = stripComment(rawLine).trimmingASCIIWhitespace()
      if line.isEmpty { continue }
      if let entity = activeEntity {
        if line == "}" {
          activeEntity = nil
        } else {
          builder.appendMember(line, toNodeID: entity)
        }
        continue
      }
      if line.hasSuffix("{") {
        let name = String(line.dropLast()).trimmingASCIIWhitespace()
        if let id = builder.upsertNode(id: name, label: name, shape: .entityBox) {
          activeEntity = id
        }
        continue
      }
      if !parseERRelation(line, into: &builder), line.contains("--") || line.contains("..") {
        builder.isComplete = false
      }
    }
    if activeEntity != nil { builder.isComplete = false }
  }

  private static func parseERRelation(
    _ line: String,
    into builder: inout MermaidDiagramBuilder
  ) -> Bool {
    let connectors = ["--", ".."]
    for conn in connectors {
      guard let range = firstRange(of: conn, in: line) else { continue }
      let leftPart = String(line[..<range.lowerBound])
      var rightPart = String(line[range.upperBound...])
      var label: String?
      if let colon = rightPart.firstIndex(of: ":") {
        label = unquote(String(rightPart[rightPart.index(after: colon)...]))
        rightPart = String(rightPart[..<colon])
      }
      let fromTokens = splitASCIIWhitespace(leftPart)
      let toTokens = splitASCIIWhitespace(rightPart)
      guard let fromRaw = fromTokens.first, let toRaw = toTokens.last else {
        builder.isComplete = false
        return true
      }
      let fromName =
        fromTokens.count >= 2 ? fromRaw : stripERCardinalitySuffix(fromRaw)
      let toName =
        toTokens.count >= 2 ? toRaw : stripERCardinalityPrefix(toRaw)
      guard !fromName.isEmpty, !toName.isEmpty else {
        builder.isComplete = false
        return true
      }
      if let fromID = builder.upsertNode(id: fromName, label: fromName, shape: .entityBox),
        let toID = builder.upsertNode(id: toName, label: toName, shape: .entityBox)
      {
        builder.addEdge(
          from: fromID,
          to: toID,
          label: label,
          style: conn == ".." ? .dotted : .solid,
          hasArrow: false
        )
      }
      return true
    }
    return false
  }

  private static func stripERCardinalitySuffix(_ token: String) -> String {
    let suffixes = ["||", "|o", "o|", "}|", "|{", "}o", "o{", "|", "}", "{"]
    var result = token
    for suffix in suffixes where result.hasSuffix(suffix) {
      result = String(result.dropLast(suffix.count))
      break
    }
    return result.trimmingASCIIWhitespace()
  }

  private static func stripERCardinalityPrefix(_ token: String) -> String {
    let prefixes = ["||", "|o", "o|", "}|", "|{", "}o", "o{", "|", "}", "{"]
    var result = token
    for prefix in prefixes where result.hasPrefix(prefix) {
      result = String(result.dropFirst(prefix.count))
      break
    }
    return result.trimmingASCIIWhitespace()
  }
}
