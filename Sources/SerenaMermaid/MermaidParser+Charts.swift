private import SerenaCore

extension MermaidParser {
  // MARK: - Pie Chart

  internal static func parsePie(
    headerRest: String,
    lines: [String],
    into builder: inout MermaidDiagramBuilder
  ) {
    let lowerRest = headerRest.lowercasedASCII()
    if lowerRest.contains("showdata") {
      builder.showData = true
    }
    if let titleRange = firstRange(of: "title ", in: headerRest, caseInsensitiveASCII: true) {
      let titleText = String(headerRest[titleRange.upperBound...]).trimmingASCIIWhitespace()
      if !titleText.isEmpty { builder.title = unquote(titleText) }
    }
    for rawLine in lines {
      let line = stripComment(rawLine).trimmingASCIIWhitespace()
      if line.isEmpty { continue }
      let lower = line.lowercasedASCII()
      if lower == "showdata" {
        builder.showData = true
        continue
      }
      if lower.hasPrefix("title ") {
        let titleText = String(line.dropFirst(6)).trimmingASCIIWhitespace()
        if !titleText.isEmpty { builder.title = unquote(titleText) }
        continue
      }
      guard let colon = line.lastIndex(of: ":") else {
        builder.isComplete = false
        continue
      }
      let label = unquote(String(line[..<colon]))
      let numStr = String(line[line.index(after: colon)...]).trimmingASCIIWhitespace()
      guard !label.isEmpty, let value = Double(numStr), value.isFinite, value > 0 else {
        builder.isComplete = false
        continue
      }
      if builder.pieItems.count < maxNodes {
        builder.pieItems.append(MermaidPieItem(label: label, value: value))
      } else {
        builder.wasTruncated = true
      }
    }
  }
}

extension MermaidParser {
  // MARK: - Gantt Chart

  internal static func parseGantt(lines: [String], into builder: inout MermaidDiagramBuilder) {
    var currentSection = "Tasks"
    var endByTaskID: [String: Double] = [:]
    var cursorDay: Double = 0
    var baseDateDay: Double?

    for rawLine in lines {
      let line = stripComment(rawLine).trimmingASCIIWhitespace()
      if line.isEmpty { continue }
      let lower = line.lowercasedASCII()
      if lower.hasPrefix("title ") {
        builder.title = String(line.dropFirst(6)).trimmingASCIIWhitespace()
        continue
      }
      if lower.hasPrefix("dateformat ") || lower.hasPrefix("axisformat ")
        || lower.hasPrefix("excludes ") || lower.hasPrefix("todaymarker ")
      {
        continue
      }
      if lower.hasPrefix("section ") {
        let sec = String(line.dropFirst(8)).trimmingASCIIWhitespace()
        if !sec.isEmpty { currentSection = sec }
        continue
      }
      guard let colon = line.firstIndex(of: ":") else {
        builder.isComplete = false
        continue
      }
      let taskTitle = String(line[..<colon]).trimmingASCIIWhitespace()
      let spec = String(line[line.index(after: colon)...]).trimmingASCIIWhitespace()
      guard !taskTitle.isEmpty, !spec.isEmpty else {
        builder.isComplete = false
        continue
      }
      guard builder.ganttTasks.count < maxNodes else {
        builder.wasTruncated = true
        continue
      }
      let task = parseGanttTask(
        title: taskTitle,
        spec: spec,
        section: currentSection,
        index: builder.ganttTasks.count,
        cursorDay: &cursorDay,
        baseDateDay: &baseDateDay,
        endByTaskID: &endByTaskID
      )
      builder.ganttTasks.append(task)
    }
  }

  private static func parseGanttTask(
    title: String,
    spec: String,
    section: String,
    index: Int,
    cursorDay: inout Double,
    baseDateDay: inout Double?,
    endByTaskID: inout [String: Double]
  ) -> MermaidGanttTask {
    let rawParts = spec.split(separator: ",").map { String($0).trimmingASCIIWhitespace() }
    var isDone = false
    var isActive = false
    var isCritical = false
    var isMilestone = false
    var remaining: [String] = []

    for part in rawParts where !part.isEmpty {
      switch part.lowercasedASCII() {
      case "done": isDone = true
      case "active": isActive = true
      case "crit": isCritical = true
      case "milestone": isMilestone = true
      default: remaining.append(part)
      }
    }

    var taskID = "task_\(index)"
    var startDay = cursorDay
    var durationDays: Double = isMilestone ? 0.5 : 3.0

    for item in remaining {
      let lower = item.lowercasedASCII()
      if lower.hasPrefix("after ") {
        let deps = splitASCIIWhitespace(String(item.dropFirst(6)))
        var maxEnd = startDay
        var foundDep = false
        for dep in deps {
          if let end = endByTaskID[dep] {
            maxEnd = foundDep ? max(maxEnd, end) : end
            foundDep = true
          }
        }
        if foundDep { startDay = maxEnd }
      } else if let dur = parseGanttDurationDays(lower) {
        durationDays = dur
      } else if let dateDay = parseISODateDays(item) {
        if baseDateDay == nil { baseDateDay = dateDay }
        let relative = dateDay - (baseDateDay ?? dateDay)
        if relative >= 0 && startDay == cursorDay {
          startDay = relative
        } else if relative > startDay {
          durationDays = max(relative - startDay, 0.5)
        }
      } else {
        taskID = item
      }
    }

    let maxGanttDay = 36_500.0
    let clampedStart = startDay.isFinite ? min(max(startDay, 0.0), maxGanttDay * 10.0) : 0.0
    let minDur = isMilestone ? 0.5 : 1.0
    let safeDuration =
      durationDays.isFinite ? min(max(durationDays, minDur), maxGanttDay) : minDur
    let rawEnd = clampedStart + safeDuration
    let endDay = rawEnd.isFinite ? min(rawEnd, maxGanttDay * 10.0) : maxGanttDay * 10.0
    endByTaskID[taskID] = endDay
    cursorDay = max(cursorDay, endDay)
    return MermaidGanttTask(
      id: taskID,
      title: title,
      section: section,
      startDay: clampedStart,
      durationDays: safeDuration,
      isMilestone: isMilestone,
      isDone: isDone,
      isActive: isActive,
      isCritical: isCritical
    )
  }

  private static func parseGanttDurationDays(_ lower: String) -> Double? {
    guard lower.count >= 2 else { return nil }
    let unit = lower.last
    let numberStr = String(lower.dropLast())
    guard let value = Double(numberStr), value.isFinite, value >= 0 else { return nil }
    let maxDays = 36_500.0
    let scaled: Double
    switch unit {
    case "d": scaled = value
    case "w": scaled = value * 7.0
    case "h": scaled = value / 24.0
    case "m": scaled = value / 1_440.0
    default: return nil
    }
    guard scaled.isFinite else { return maxDays }
    return min(scaled, maxDays)
  }

  private static func parseISODateDays(_ token: String) -> Double? {
    let parts = token.split(separator: "-")
    guard parts.count == 3,
      let year = Int(parts[0]),
      let month = Int(parts[1]),
      let day = Int(parts[2]),
      year >= 1_900, year <= 2_999,
      month >= 1, month <= 12,
      day >= 1, day <= 31
    else { return nil }
    return Double((year - 2_000) * 365 + (month - 1) * 30 + (day - 1))
  }
}

extension MermaidParser {
  // MARK: - Mindmap

  internal static func parseMindmap(lines: [String], into builder: inout MermaidDiagramBuilder) {
    var stack: [(indent: Int, nodeID: String)] = []
    var seq = 0

    for rawLine in lines {
      let stripped = stripComment(rawLine)
      let trimmed = stripped.trimmingASCIIWhitespace()
      if trimmed.isEmpty { continue }
      let lower = trimmed.lowercasedASCII()
      if lower.hasPrefix("::icon(") || lower.hasPrefix(":::") { continue }

      let indent = leadingIndentWidth(stripped)
      let parsed = parseMindmapNode(trimmed)
      let isRoot = stack.isEmpty
      let nodeID = "mm_\(seq)"
      seq += 1
      let shape: MermaidNodeShape = isRoot ? .mindmapRoot : parsed.shape

      while let top = stack.last, top.indent >= indent {
        _ = stack.popLast()
      }
      let depth = stack.count
      guard
        let createdID = builder.upsertNode(
          id: nodeID,
          label: parsed.label,
          shape: shape,
          depth: depth
        )
      else { continue }
      if let parent = stack.last {
        builder.addEdge(from: parent.nodeID, to: createdID, style: .solid, hasArrow: false)
      }
      stack.append((indent: indent, nodeID: createdID))
    }
  }

  private static func leadingIndentWidth(_ line: String) -> Int {
    var width = 0
    for ch in line {
      if ch == " " {
        width += 1
      } else if ch == "\t" {
        width += 2
      } else {
        break
      }
    }
    return width
  }

  private static func parseMindmapNode(_ text: String) -> (label: String, shape: MermaidNodeShape) {
    let spec = parseNodeSpec(text)
    if let label = spec.label, !label.isEmpty {
      return (label, spec.shape == .rect ? .mindmapNode : spec.shape)
    }
    return (unquote(text), .mindmapNode)
  }
}

extension MermaidParser {
  // MARK: - Timeline

  internal static func parseTimeline(lines: [String], into builder: inout MermaidDiagramBuilder) {
    var lastPeriodID: String?
    var seq = 0

    for rawLine in lines {
      let line = stripComment(rawLine).trimmingASCIIWhitespace()
      if line.isEmpty { continue }
      let lower = line.lowercasedASCII()
      if lower.hasPrefix("title ") {
        builder.title = String(line.dropFirst(6)).trimmingASCIIWhitespace()
        continue
      }
      if lower.hasPrefix("section ") { continue }

      if line.hasPrefix(":") {
        let event = String(line.dropFirst()).trimmingASCIIWhitespace()
        if let pid = lastPeriodID, !event.isEmpty {
          builder.appendMember(event, toNodeID: pid)
        }
        continue
      }

      let parts = line.split(separator: ":", omittingEmptySubsequences: false).map {
        String($0).trimmingASCIIWhitespace()
      }
      guard let periodLabel = parts.first, !periodLabel.isEmpty else { continue }
      let pid = "tl_\(seq)"
      seq += 1
      guard
        let createdID = builder.upsertNode(
          id: pid,
          label: periodLabel,
          shape: .timelinePeriod,
          depth: seq - 1
        )
      else { continue }
      for event in parts.dropFirst() where !event.isEmpty {
        builder.appendMember(event, toNodeID: createdID)
      }
      if let prev = lastPeriodID {
        builder.addEdge(from: prev, to: createdID, style: .solid, hasArrow: true)
      }
      lastPeriodID = createdID
    }
  }
}

extension MermaidParser {
  // MARK: - GitGraph

  private struct GitGraphState {
    var branchLane: [String: Int] = ["main": 0]
    var branchHead: [String: String] = [:]
    var currentBranch = "main"
    var commitSeq = 0
  }

  internal static func parseGitGraph(lines: [String], into builder: inout MermaidDiagramBuilder) {
    var state = GitGraphState()
    for rawLine in lines {
      let line = stripComment(rawLine).trimmingASCIIWhitespace()
      if line.isEmpty { continue }
      let tokens = splitASCIIWhitespace(line)
      guard let cmd = tokens.first?.lowercasedASCII() else { continue }
      handleGitCommand(cmd, tokens: tokens, line: line, state: &state, into: &builder)
    }
  }

  private static func handleGitCommand(
    _ cmd: String,
    tokens: [String],
    line: String,
    state: inout GitGraphState,
    into builder: inout MermaidDiagramBuilder
  ) {
    switch cmd {
    case "commit":
      state.commitSeq += 1
      let id = extractGitAttribute("id", from: line) ?? "c\(state.commitSeq)"
      let tag = extractGitAttribute("tag", from: line)
      let label = tag.map { "\(id) (\($0))" } ?? id
      appendGitCommit(id: id, label: label, mergeFrom: nil, state: &state, into: &builder)
    case "branch":
      guard tokens.count >= 2 else {
        builder.isComplete = false
        return
      }
      let name = unquote(tokens[1])
      if state.branchLane[name] == nil {
        guard state.branchLane.count < maxNodes else {
          builder.wasTruncated = true
          return
        }
        state.branchLane[name] = state.branchLane.count
      }
      if state.branchHead[name] == nil {
        state.branchHead[name] = state.branchHead[state.currentBranch]
      }
      state.currentBranch = name
    case "checkout", "switch":
      guard tokens.count >= 2 else {
        builder.isComplete = false
        return
      }
      let name = unquote(tokens[1])
      if state.branchLane[name] == nil {
        guard state.branchLane.count < maxNodes else {
          builder.wasTruncated = true
          return
        }
        state.branchLane[name] = state.branchLane.count
      }
      state.currentBranch = name
    case "merge":
      guard tokens.count >= 2 else {
        builder.isComplete = false
        return
      }
      state.commitSeq += 1
      let id = extractGitAttribute("id", from: line) ?? "m\(state.commitSeq)"
      appendGitCommit(
        id: id,
        label: id,
        mergeFrom: unquote(tokens[1]),
        state: &state,
        into: &builder
      )
    case "cherry-pick":
      state.commitSeq += 1
      let srcID = extractGitAttribute("id", from: line) ?? "cp\(state.commitSeq)"
      appendGitCommit(
        id: "cp_\(state.commitSeq)",
        label: "cp:\(srcID)",
        mergeFrom: nil,
        state: &state,
        into: &builder
      )
    default:
      break
    }
  }

  private static func appendGitCommit(
    id: String,
    label: String,
    mergeFrom sourceBranch: String?,
    state: inout GitGraphState,
    into builder: inout MermaidDiagramBuilder
  ) {
    let lane = state.branchLane[state.currentBranch] ?? 0
    guard
      let created = builder.upsertNode(
        id: id,
        label: label,
        shape: .gitCommit,
        subgraph: state.currentBranch,
        depth: lane
      )
    else { return }
    if let parent = state.branchHead[state.currentBranch] {
      builder.addEdge(from: parent, to: created, style: .solid, hasArrow: false)
    }
    if let sourceBranch,
      let mergedHead = state.branchHead[sourceBranch],
      mergedHead != state.branchHead[state.currentBranch]
    {
      builder.addEdge(from: mergedHead, to: created, style: .dotted, hasArrow: true)
    }
    state.branchHead[state.currentBranch] = created
  }

  private static func extractGitAttribute(_ key: String, from line: String) -> String? {
    let needle = "\(key):"
    guard let range = firstRange(of: needle, in: line, caseInsensitiveASCII: true) else {
      return nil
    }
    let tail = String(line[range.upperBound...]).trimmingASCIIWhitespace()
    guard !tail.isEmpty else { return nil }
    if tail.hasPrefix("\"") {
      let afterOpen = tail.dropFirst()
      if let close = afterOpen.firstIndex(of: "\"") {
        return String(afterOpen[..<close])
      }
      return String(afterOpen)
    }
    return splitASCIIWhitespace(tail).first
  }
}
