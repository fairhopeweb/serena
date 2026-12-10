extension MermaidLayout {
  // MARK: - Pie Chart Layout

  internal static func layoutPie(_ diagram: MermaidDiagram, maxWidth: Float) -> MermaidScene {
    let items = diagram.pieItems.filter { $0.value.isFinite && $0.value > 0 }
    let total = items.reduce(0.0) { $0 + $1.value }
    guard !items.isEmpty, total.isFinite, total > 0 else {
      return MermaidScene(kind: .pie, title: diagram.title, width: 0, height: 0)
    }
    let titleOffset: Float = diagram.title == nil ? 0 : 28
    let radius: Float = 82
    let pad: Float = 24
    let stackLegendBelow = maxWidth < 360
    let center = SIMD2<Float>(pad + radius + 10, pad + titleOffset + radius)
    let legendX = stackLegendBelow ? pad : (center.x + radius + 36)
    let legendStartY = stackLegendBelow ? (center.y + radius + 24) : (pad + titleOffset + 12)
    let built = buildPieSlices(
      items: items,
      total: total,
      showData: diagram.showData,
      center: center,
      radius: radius,
      legendX: legendX,
      legendStartY: legendStartY
    )
    let maxLegendLen = built.labels.map(\.text.count).max() ?? 10
    let legendNeededW = legendX + Float(maxLegendLen) * 6.8 + 36
    let sceneWidth: Float
    if stackLegendBelow {
      sceneWidth = max(center.x + radius + pad, min(legendNeededW, maxWidth))
    } else {
      let minLegendW = legendX + 80
      sceneWidth = max(minLegendW, min(max(legendNeededW, 360), maxWidth))
    }
    let sceneHeight = max(center.y + radius + pad, built.legendEndY + pad)
    let allLabels = makeTitleLabels(title: diagram.title, width: sceneWidth) + built.labels
    return MermaidScene(
      kind: .pie,
      title: diagram.title,
      width: sceneWidth,
      height: sceneHeight,
      slices: built.slices,
      labels: allLabels
    )
  }

  private static func buildPieSlices(
    items: [MermaidPieItem],
    total: Double,
    showData: Bool,
    center: SIMD2<Float>,
    radius: Float,
    legendX: Float,
    legendStartY: Float
  ) -> (slices: [MermaidPieSlice], labels: [MermaidLayoutLabel], legendEndY: Float) {
    var slices: [MermaidPieSlice] = []
    var labels: [MermaidLayoutLabel] = []
    var angle = -Float.pi * 0.5
    var legendY = legendStartY

    for (idx, item) in items.enumerated() {
      let fraction = item.value / total
      let sweep = Float(fraction * 2.0 * Double.pi)
      let pct = fraction * 100.0
      slices.append(
        MermaidPieSlice(
          label: item.label,
          value: item.value,
          percentage: pct,
          center: center,
          radius: radius,
          startAngle: angle,
          endAngle: angle + sweep,
          colorIndex: idx % 6
        )
      )
      angle += sweep
      let pctRounded = Int((pct * 10.0).rounded())
      let pctText = "\(pctRounded / 10).\(pctRounded % 10)%"
      let legendText =
        showData
        ? "\(item.label) (\(formatPieValue(item.value)), \(pctText))"
        : "\(item.label) (\(pctText))"
      labels.append(
        MermaidLayoutLabel(
          text: legendText,
          position: SIMD2(legendX + 16, legendY),
          fontSize: 11.5,
          swatchColorIndex: idx % 6
        )
      )
      legendY += 22
    }
    return (slices, labels, legendY)
  }

  private static func formatPieValue(_ value: Double) -> String {
    guard value.isFinite else { return "0" }
    let rounded = value.rounded()
    if abs(value - rounded) < 1e-6 && abs(rounded) < Double(Int.max / 2) {
      return "\(Int(rounded))"
    }
    guard abs(value) < Double(Int.max / 20) else { return "\(value)" }
    let tenths = Int((value * 10.0).rounded())
    return "\(tenths / 10).\(abs(tenths % 10))"
  }
}

extension MermaidLayout {
  // MARK: - Gantt Chart Layout

  private static let maxGanttLayoutDay = 365_000.0

  internal static func layoutGantt(_ diagram: MermaidDiagram, maxWidth: Float) -> MermaidScene {
    let tasks = diagram.ganttTasks
    guard !tasks.isEmpty else {
      return MermaidScene(kind: .gantt, title: diagram.title, width: 0, height: 0)
    }
    let (minDay, span) = ganttDaySpan(tasks)
    let pad: Float = 20
    let labelColW: Float = 152
    let sceneWidth = max(min(maxWidth, 680), 380)
    let trackX = pad + labelColW
    let trackW = max(sceneWidth - trackX - pad, 140)
    let titleOffset: Float = diagram.title == nil ? 0 : 28

    var labels = makeTitleLabels(title: diagram.title, width: sceneWidth)
    for frac in [0.0, 0.5, 1.0] {
      let rawDay = (minDay + span * frac).rounded()
      let safeDay = rawDay.isFinite ? min(max(rawDay, 0.0), Double(Int.max / 2)) : 0.0
      let dayVal = Int(safeDay)
      labels.append(
        MermaidLayoutLabel(
          text: "Day \(dayVal)",
          position: SIMD2(trackX + trackW * Float(frac), pad + titleOffset + 4),
          fontSize: 10.5,
          isMuted: true,
          centered: frac > 0 && frac < 1
        )
      )
    }

    let built = buildGanttRows(
      tasks: tasks,
      minDay: minDay,
      span: span,
      pad: pad,
      trackX: trackX,
      trackW: trackW,
      startY: pad + titleOffset + 20
    )
    labels.append(contentsOf: built.labels)
    return MermaidScene(
      kind: .gantt,
      title: diagram.title,
      width: sceneWidth,
      height: built.endY + pad,
      bars: built.bars,
      labels: labels
    )
  }

  private static func sanitizeGanttTask(
    _ task: MermaidGanttTask
  ) -> (start: Double, duration: Double) {
    let minDur = task.isMilestone ? 0.5 : 1.0
    let start =
      (task.startDay.isFinite && task.startDay >= 0.0)
      ? min(task.startDay, maxGanttLayoutDay) : 0.0
    let duration =
      (task.durationDays.isFinite && task.durationDays > 0.0)
      ? min(max(task.durationDays, minDur), maxGanttLayoutDay) : minDur
    return (start, duration)
  }

  private static func ganttDaySpan(_ tasks: [MermaidGanttTask]) -> (minDay: Double, span: Double) {
    var minDay = Double.greatestFiniteMagnitude
    var maxDay = 0.0
    for task in tasks {
      let (start, duration) = sanitizeGanttTask(task)
      minDay = min(minDay, start)
      maxDay = max(maxDay, start + duration)
    }
    let safeMin = minDay.isFinite ? minDay : 0.0
    let rawSpan = maxDay - safeMin
    let safeSpan = (rawSpan.isFinite && rawSpan > 0.0) ? max(rawSpan, 1.0) : 1.0
    return (safeMin, safeSpan)
  }

  private static func buildGanttRows(
    tasks: [MermaidGanttTask],
    minDay: Double,
    span: Double,
    pad: Float,
    trackX: Float,
    trackW: Float,
    startY: Float
  ) -> (bars: [MermaidGanttBar], labels: [MermaidLayoutLabel], endY: Float) {
    var y = startY
    var bars: [MermaidGanttBar] = []
    var labels: [MermaidLayoutLabel] = []
    var currentSection = ""
    var sectionIndex = -1

    for task in tasks {
      if task.section != currentSection {
        currentSection = task.section
        sectionIndex += 1
        labels.append(
          MermaidLayoutLabel(
            text: currentSection,
            position: SIMD2(pad, y + 6),
            fontSize: 11.5,
            isBold: true,
            isMuted: true
          )
        )
        y += 22
      }
      labels.append(
        MermaidLayoutLabel(text: task.title, position: SIMD2(pad + 6, y + 10), fontSize: 11.0)
      )
      let (start, duration) = sanitizeGanttTask(task)
      let startFrac = MermaidLayoutGeometry.clamp(Float((start - minDay) / span), min: 0, max: 1)
      let durFrac = MermaidLayoutGeometry.clamp(Float(duration / span), min: 0, max: 1)
      let barW = task.isMilestone ? 18 : max(durFrac * trackW, 16)
      bars.append(
        MermaidGanttBar(
          id: task.id,
          title: task.title,
          section: task.section,
          rect: MermaidRect(x: trackX + startFrac * trackW, y: y, width: barW, height: 20),
          isMilestone: task.isMilestone,
          isDone: task.isDone,
          isActive: task.isActive,
          isCritical: task.isCritical,
          colorIndex: max(sectionIndex, 0) % 6
        )
      )
      y += 28
    }
    return (bars, labels, y)
  }
}
