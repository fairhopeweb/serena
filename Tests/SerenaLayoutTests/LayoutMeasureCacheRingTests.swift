import SerenaCore
import SerenaLayout
import Testing

@Suite("SerenaLayout Multi-Probe MeasureCacheRing")
struct LayoutMeasureCacheRingTests {
  @Test("Nested Flex groups hit multi-probe measureCache on clean siblings when one leaf mutates")
  func nestedFlexCleanSiblingsHitMeasureCache() {
    var store = LayoutStore(capacity: 256)
    let root = store.addNode(
      style: CompactStyle(
        display: .flex,
        direction: .column,
        alignItems: .start,
        rowGap: 4,
        width: .points(1_440),
        height: .points(900)
      )
    )

    var groupIDs: [LayoutNodeID] = []
    var firstGroupLeaf: LayoutNodeID?
    var leafWidths: [LayoutNodeID: Float] = [:]

    for g in 0..<10 {
      let group = store.addNode(
        style: CompactStyle(display: .flex, direction: .column, alignItems: .start, rowGap: 2)
      )
      var rowIDs: [LayoutNodeID] = []
      for r in 0..<20 {
        let row = store.addNode(
          style: CompactStyle(
            display: .flex, direction: .row, alignItems: .center,
            padding: EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8),
            columnGap: 8
          )
        )
        let dot = store.addNode(
          style: CompactStyle(width: .points(8), height: .points(8))
        )
        let title = store.addNode(style: CompactStyle())
        let spacer = store.addNode(style: CompactStyle(flexGrow: 1))
        let countLeaf = store.addNode(style: CompactStyle())
        leafWidths[title] = Float(60 + (g * 20 + r) % 30)
        leafWidths[countLeaf] = 16
        if g == 0 && r == 0 { firstGroupLeaf = countLeaf }
        store.setChildren([dot, title, spacer, countLeaf], for: row)
        rowIDs.append(row)
      }
      store.setChildren(rowIDs, for: group)
      groupIDs.append(group)
    }
    store.setChildren(groupIDs, for: root)

    // Initial full solve computes every node.
    store.computeLayout(root: root, availableWidth: 1_440, availableHeight: 900) { id, _, _ in
      leafWidths[id].map { LeafMeasurement(size: SIMD2($0, 16)) } ?? .zero
    }
    let totalNodes = store.liveNodeCount
    #expect(totalNodes == 1 + 10 * (1 + 20 * 5))
    #expect(store.lastComputedNodeCount == totalNodes)

    // Mutate one leaf in group 0 only -> 9 clean sibling groups must hit measureCache + finalCache!
    guard let dirtyLeaf = firstGroupLeaf else {
      Issue.record("Missing dirtyLeaf")
      return
    }
    leafWidths[dirtyLeaf] = 24
    store.markDirty(dirtyLeaf)
    store.computeLayout(root: root, availableWidth: 1_440, availableHeight: 900) { id, _, _ in
      leafWidths[id].map { LeafMeasurement(size: SIMD2($0, 16)) } ?? .zero
    }

    // Only root + group 0 (<= 103 nodes) should be recomputed; 9 sibling groups (~909 nodes) hit!
    #expect(store.lastComputedNodeCount <= 110)
    #expect(store.lastCacheHitCount >= 20)
    #expect(store.layout(of: dirtyLeaf).width == 24)

    // Invalidating style on a clean group must cleanly clear its measureCache and recompute.
    let targetGroup = groupIDs[5]
    let widthBefore = store.layout(of: targetGroup).width
    store.setStyle(
      CompactStyle(
        display: .flex, direction: .column, alignItems: .start,
        padding: EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6),
        rowGap: 2
      ),
      for: targetGroup
    )
    store.computeLayout(root: root, availableWidth: 1_440, availableHeight: 900) { id, _, _ in
      leafWidths[id].map { LeafMeasurement(size: SIMD2($0, 16)) } ?? .zero
    }
    #expect(store.lastComputedNodeCount <= 110)
    #expect(store.layout(of: targetGroup).width == widthBefore + 12)
  }

  @Test("Non-finite available dimensions never poison MeasureCacheRing slots")
  func nonFiniteDimensionsDoNotPoisonMeasureCache() {
    var store = LayoutStore(capacity: 16)
    let root = store.addNode(
      style: CompactStyle(display: .flex, direction: .column, alignItems: .start)
    )
    let leaf = store.addNode(style: CompactStyle(width: .points(80), height: .points(24)))
    store.setChildren([leaf], for: root)

    store.computeLayout(root: root, availableWidth: .nan, availableHeight: .nan) { _, _, _ in
      .zero
    }
    store.computeLayout(root: root, availableWidth: 300, availableHeight: 200) { _, _, _ in
      .zero
    }
    let rect = store.layout(of: leaf)
    #expect(rect.width == 80 && rect.height == 24)
  }
}
