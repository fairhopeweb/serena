import Serena
import SerenaRender
import SerenaTesting
import Testing

@testable import SerenaStudio

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite("Studio Events 50k Table Header")
@AppActor
struct EventsHeaderTests {
  private struct ColSpec: Sendable {
    let id: String
    let title: String
    let a11y: String
    let align: HorizontalAlignment
    let cellIndex: Int
    let ascSample: String
    let descSample: String
  }

  private static let cols: [ColSpec] = [
    ColSpec(
      id: "seq", title: "#", a11y: "Sequence", align: .trailing, cellIndex: 0,
      ascSample: "#1025", descSample: "#48976"
    ),
    ColSpec(
      id: "sub", title: "SUB", a11y: "Subsystem", align: .center, cellIndex: 1,
      ascSample: "CI", descSample: "UI"
    ),
    ColSpec(
      id: "state", title: "STATE", a11y: "State", align: .center, cellIndex: 2,
      ascSample: "200", descSample: "SYNC"
    ),
    ColSpec(
      id: "dur", title: "TIME", a11y: "Time", align: .trailing, cellIndex: 4,
      ascSample: "1.0ms", descSample: "5.8ms"
    ),
  ]

  @Test func deterministicColumnSortOrderAndDefaultPreservation() {
    let defRow = StudioModel.eventEntry(
      at: 1_024, sort: StudioTableSort(columnID: "seq", direction: .descending)
    )
    #expect(defRow.sequence == 48_976 && defRow.subsystem == "NIO")
    #expect(defRow.state == "200" && defRow.duration == "2.2ms")

    let n = StudioModel.totalEventRows
    for col in ["seq", "sub", "state", "dur"] {
      for dir in [StudioSortDirection.ascending, .descending] {
        let sort = StudioTableSort(columnID: col, direction: dir)
        var seen = Array(repeating: false, count: n)
        var prev: StudioEventEntry?
        for idx in 0..<n {
          let e = StudioModel.eventEntry(at: idx, sort: sort)
          #expect(e.sequence >= 1 && e.sequence <= n && !seen[e.sequence - 1])
          seen[e.sequence - 1] = true
          if let p = prev {
            let cmp: Int =
              switch col {
              case "sub": p.subsystem == e.subsystem ? 0 : (p.subsystem < e.subsystem ? -1 : 1)
              case "state": p.state == e.state ? 0 : (p.state < e.state ? -1 : 1)
              case "dur": p.duration == e.duration ? 0 : (p.duration < e.duration ? -1 : 1)
              default: p.sequence == e.sequence ? 0 : (p.sequence < e.sequence ? -1 : 1)
              }
            let tie = p.sequence < e.sequence ? -1 : 1
            let ordered =
              dir == .ascending
              ? (cmp < 0 || (cmp == 0 && tie < 0))
              : (cmp > 0 || (cmp == 0 && tie > 0))
            #expect(ordered, "Out of order for \(col) \(dir) at row \(idx)")
          }
          prev = e
        }
      }
    }
  }

  @Test(arguments: [(1280, 800), (760, 400)])
  func headerButtonsFitWithoutClippingOrOverlapAcrossAllColumns(
    viewport: (Int, Int)
  ) async throws {
    let model = StudioModel.preset(
      for: "default", knobStore: StudioKnobs.makeStore(), telemetry: StudioTelemetry(repoPath: nil)
    )
    let session = try await HeadlessSession(
      width: viewport.0, height: viewport.1, scale: 1.0, reducedMotion: true
    ) { StudioView(model: model) }
    try await session.settle(maxFrames: 2)

    let widths = try await Self.measureLabelWidths()
    try await Self.checkHeader(
      in: session, activeID: "seq", dir: .descending, sample: "#48976", naturalWidths: widths
    )

    for col in Self.cols {
      let key = "studio-events.col.\(col.id)"
      let before = try await session.framebuffer()
      if model.eventSort.columnID == col.id {
        #expect(try await session.press(id: key))
      } else {
        let pt = try await Self.center(of: key, in: session)
        try await session.click(at: pt)
      }
      try await session.settle(maxFrames: 2)
      #expect(PixelDiff.compare(before, try await session.framebuffer()).mismatchedPixels > 0)
      #expect(model.eventSort == StudioTableSort(columnID: col.id, direction: .ascending))
      try await Self.checkHeader(
        in: session, activeID: col.id, dir: .ascending, sample: col.ascSample, naturalWidths: widths
      )

      #expect(try await session.press(id: key))
      try await session.settle(maxFrames: 2)
      #expect(model.eventSort == StudioTableSort(columnID: col.id, direction: .descending))
      try await Self.checkHeader(
        in: session, activeID: col.id, dir: .descending, sample: col.descSample,
        naturalWidths: widths
      )
    }

    #expect(try await session.press(id: "studio-events.col.state"))
    #expect(try await session.focus(id: "studio-events.col.state"))
    try await session.settle(maxFrames: 2)
    try await Self.checkHeader(
      in: session, activeID: "state", dir: .ascending, sample: "200", naturalWidths: widths
    )
  }

  @Test func minimumViewportMaxSidebarKeepsHeaderAndTailReachable() async throws {
    let model = StudioModel.preset(
      for: "default", knobStore: StudioKnobs.makeStore(), telemetry: StudioTelemetry(repoPath: nil)
    )
    model.updateSidebarRatio(0.44)
    let session = try await HeadlessSession(
      width: 760, height: 400, scale: 1.0, theme: .dark, reducedMotion: true
    ) { StudioView(model: model) }
    try await session.settle(maxFrames: 2)

    let root = try await Self.decodeTree(in: session)
    let tailRect = try #require(root.node(forKey: "studio-events-tail-button")?.bounds)
    #expect(tailRect.width >= 24 && tailRect.height >= 24 && tailRect.maxX <= 760.5)
    let headerRect = try #require(root.node(forKey: "studio-events.header")?.bounds)
    #expect(abs(headerRect.height - StudioModel.eventHeaderHeight) < 0.5)

    #expect(try await session.press(id: "studio-events-tail-button"))
    try await session.settle(maxFrames: 2)

    let afterTail = try await Self.decodeTree(in: session)
    let tableRect = try #require(afterTail.node(forKey: "studio-events-table")?.bounds)
    let tailRow = try #require(afterTail.node(forKey: "studio-events.row.49999"))
    let tailRowRect = try #require(tailRow.bounds)
    #expect(tailRowRect.y >= headerRect.maxY && tailRowRect.maxY <= tableRect.maxY + 0.5)
    #expect(tailRow.firstText()?.label == "#1")

    model.scrollEvents(by: 120)
    try await session.settle(maxFrames: 2)
    let afterScroll = try await Self.decodeTree(in: session)
    let scrolledLast = try #require(afterScroll.node(forKey: "studio-events.row.49999")?.bounds)
    #expect(scrolledLast.y >= headerRect.maxY && scrolledLast.maxY <= tableRect.maxY + 0.5)
    #expect(try await session.snapPNG().starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
  }

  @Test func rowSelectionTracksEventSequenceAcrossSortChanges() async throws {
    let model = StudioModel.preset(
      for: "default", knobStore: StudioKnobs.makeStore(), telemetry: StudioTelemetry(repoPath: nil)
    )
    let session = try await HeadlessSession(
      width: 760, height: 400, scale: 1.0, reducedMotion: true
    ) { StudioView(model: model) }
    try await session.settle(maxFrames: 2)

    // Press displayed row 1024 under default `seq` desc -> sequence #48976.
    #expect(try await session.press(id: "studio-events.row.1024"))
    try await session.settle(maxFrames: 2)
    #expect(model.selectedEventSequence == 48_976)

    // Flip to `seq` asc: displayed row 1024 is now #1025, while #48976 moved to row 48975.
    #expect(try await session.press(id: "studio-events.col.seq"))
    try await session.settle(maxFrames: 2)
    #expect(model.selectedEventSequence == 48_976)
    let atOldPosition = try await session.framebuffer()
    model.selectedEventSequence = nil
    try await session.settle(maxFrames: 2)
    #expect(PixelDiff.compare(atOldPosition, try await session.framebuffer()).mismatchedPixels == 0)

    // Re-select #48976 and jump to its new sorted position (row 48975): highlight follows #48976.
    model.selectedEventSequence = 48_976
    model.jumpEvents(toRow: 48_975)
    try await session.settle(maxFrames: 2)
    let tree = try await Self.decodeTree(in: session)
    #expect(tree.node(forKey: "studio-events.row.48975")?.firstText()?.label == "#48976")
    let highlighted = try await session.framebuffer()
    model.selectedEventSequence = nil
    try await session.settle(maxFrames: 2)
    #expect(PixelDiff.compare(highlighted, try await session.framebuffer()).mismatchedPixels > 0)
  }
}

extension EventsHeaderTests {
  private struct Snapshot: Decodable {
    let tree: Node
    struct Node: Decodable {
      let role: String
      let key: String?
      let label: String?
      let bounds: Bounds?
      let states: [String]?
      let actions: [String]?
      let children: [Node]?
      func node(forKey k: String) -> Node? {
        key == k ? self : children?.lazy.compactMap { $0.node(forKey: k) }.first
      }
      func firstText() -> Node? {
        role == "text" ? self : children?.lazy.compactMap { $0.firstText() }.first
      }
    }
    struct Bounds: Decodable {
      let x: Float
      let y: Float
      let width: Float
      let height: Float
      var maxX: Float { x + width }
      var maxY: Float { y + height }
      var midX: Float { x + width * 0.5 }
    }
  }

  private static func decodeTree(in session: HeadlessSession<StudioView>) async throws
    -> Snapshot.Node
  {
    let json = try await session.treeJSON()
    return try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8)).tree
  }

  private static func center(of key: String, in session: HeadlessSession<StudioView>) async throws
    -> SIMD2<Float>
  {
    let rect = try #require(try await decodeTree(in: session).node(forKey: key)?.bounds)
    return SIMD2(rect.midX, rect.y + rect.height * 0.5)
  }

  private static func measureLabelWidths() async throws -> [String: Float] {
    let labels = cols.flatMap { [$0.title, "\($0.title) ^", "\($0.title) v"] }
    let session = try await HeadlessSession(
      width: 400, height: 400, scale: 1, reducedMotion: true
    ) {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(Array(labels.enumerated()), id: \.offset) { pair in
          Text(pair.element)
            .lineLimit(1).font(Theme.light.typography.caption).fontWeight(.bold)
            .id("m.\(pair.offset)")
        }
      }
      .frame(width: 400, height: 400, alignment: .topLeading)
    }
    try await session.settle(maxFrames: 1)
    let json = try await session.treeJSON()
    let root = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8)).tree
    var result: [String: Float] = [:]
    for (i, label) in labels.enumerated() {
      result[label] = try #require(root.node(forKey: "m.\(i)")?.bounds).width
    }
    return result
  }

  private static func checkHeader(
    in session: HeadlessSession<StudioView>,
    activeID: String,
    dir: StudioSortDirection,
    sample: String,
    naturalWidths: [String: Float]
  ) async throws {
    let root = try await decodeTree(in: session)
    let headerRect = try #require(root.node(forKey: "studio-events.header")?.bounds)
    #expect(abs(headerRect.height - StudioModel.eventHeaderHeight) < 0.5)
    let eventColRect = try #require(root.node(forKey: "studio-events.col.event")?.bounds)
    let firstRow = try #require(root.node(forKey: "studio-events.row.1024"))
    let firstRowRect = try #require(firstRow.bounds)
    let firstCells = try #require(firstRow.children)
    try #require(firstCells.count == 5)
    let secondCells = try #require(root.node(forKey: "studio-events.row.1025")?.children)
    try #require(secondCells.count == 5)
    #expect(firstRowRect.y >= headerRect.maxY + 0.5)

    var prevMaxX: Float = -1
    for col in cols {
      let btn = try #require(root.node(forKey: "studio-events.col.\(col.id)"))
      let rect = try #require(btn.bounds)
      let isActive = col.id == activeID
      let display = "\(col.title)\(isActive ? (dir == .ascending ? " ^" : " v") : "")"
      let suffix =
        isActive ? (dir == .ascending ? ", sorted ascending" : ", sorted descending") : ""

      #expect(btn.role == "button" && btn.label == "Sort by \(col.a11y)\(suffix)")
      #expect(btn.states?.contains("focusable") == true && btn.actions?.contains("press") == true)
      #expect(rect.width >= 24 && rect.height >= 24)
      #expect(rect.y >= headerRect.y - 0.5 && rect.maxY <= headerRect.maxY + 0.5)
      #expect(rect.maxY <= firstRowRect.y && rect.x > prevMaxX)

      let text = try #require(btn.firstText())
      let textRect = try #require(text.bounds)
      let natural = try #require(naturalWidths[display])
      #expect(text.label == display && abs(textRect.height - eventColRect.height) < 1.0)
      #expect(natural <= rect.width - 4.0 && abs(textRect.width - natural) < 1.0)
      #expect(textRect.x >= rect.x - 0.5 && textRect.maxX <= rect.maxX + 0.5)
      if col.align == .trailing {
        #expect(abs(textRect.maxX - rect.maxX) <= 2.5)
      } else {
        #expect(abs(textRect.midX - rect.midX) <= 1.0)
      }

      let cell = try #require(firstCells[col.cellIndex].bounds)
      let nextCell = try #require(secondCells[col.cellIndex].bounds)
      #expect(abs(cell.x - rect.x) < 0.5 && abs(cell.width - rect.width) < 0.5)
      #expect(abs(nextCell.x - rect.x) < 0.5 && abs(nextCell.width - rect.width) < 0.5)
      if isActive { #expect(firstCells[col.cellIndex].firstText()?.label == sample) }
      prevMaxX = col.id == "state" ? eventColRect.maxX : rect.maxX
    }

    let msgRect = try #require(firstCells[3].bounds)
    #expect(abs(msgRect.x - eventColRect.x) < 0.5 && abs(msgRect.width - eventColRect.width) < 0.5)
  }
}
