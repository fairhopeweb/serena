import SerenaCore
import SerenaLayout
import SerenaRuntime
import Testing

@Suite("Custom layout visibility")
struct CustomLayoutContextTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("Nested layout sessions with identical node IDs keep independent child visibility")
  @AppActor
  func nestedCustomLayoutIsolation() async {
    let outer = await AppSession.start(width: 200, height: 100, preferNativeWebGPU: false)
    let inner = await AppSession.start(width: 200, height: 100, preferNativeWebGPU: false)
    let viewport = SIMD2<Float>(200, 100)

    func tree(_ solve: @escaping CustomLayoutSolver) -> NodeDescriptor {
      let childStyle = CompactStyle(width: .points(100), height: .points(40))
      return NodeDescriptor(
        id: 1,
        style: CompactStyle(display: .custom),
        customLayout: CustomLayoutBox(solver: solve),
        children: [
          NodeDescriptor(id: 2, style: childStyle),
          NodeDescriptor(id: 3, style: childStyle),
        ]
      )
    }

    let innerRoot = tree { context, _, _, driver in
      if driver.isPerformingLayout, let first = driver.childID(at: 0),
        let second = driver.childID(at: 1)
      {
        context.markChildHidden(first)
        driver.placeChild(second, x: 0, y: 0, width: 100, height: 40)
      }
      return LeafMeasurement(size: SIMD2(100, 40))
    }
    let outerRoot = tree { context, _, _, driver in
      if driver.isPerformingLayout, let first = driver.childID(at: 0),
        let second = driver.childID(at: 1)
      {
        driver.placeChild(first, x: 0, y: 0, width: 100, height: 40)
        _ = inner.buildCommit(root: innerRoot, viewport: viewport, at: 0)
        context.markChildHidden(second)
      }
      return LeafMeasurement(size: SIMD2(100, 40))
    }

    _ = outer.buildCommit(root: outerRoot, viewport: viewport, at: 0)
    #expect(!outer.isCustomChildHidden(2))
    #expect(outer.isCustomChildHidden(3))
    #expect(inner.isCustomChildHidden(2))
    #expect(!inner.isCustomChildHidden(3))
  }

  @Test("Probing a placed custom container cannot change its hidden children")
  @AppActor
  func customLayoutProbePreservesPlacement() async {
    let session = await AppSession.start(width: 200, height: 100, preferNativeWebGPU: false)
    let childBox = CustomLayoutBox { context, _, _, driver in
      guard let first = driver.childID(at: 0), let second = driver.childID(at: 1) else {
        return .zero
      }
      if driver.isPerformingLayout {
        driver.placeChild(first, x: 0, y: 0, width: 100, height: 40)
        context.markChildHidden(second)
        return LeafMeasurement(size: SIMD2(100, 40))
      }
      context.markChildHidden(first)
      return LeafMeasurement(size: SIMD2(20, 20))
    }
    let parentBox = CustomLayoutBox { _, _, _, driver in
      if driver.isPerformingLayout, let child = driver.childID(at: 0) {
        driver.placeChild(child, x: 0, y: 0, width: 100, height: 40)
        let probe = driver.measureChild(
          child, availableWidth: .maxContent, availableHeight: .maxContent)
        #expect(probe.size == SIMD2(20, 20))
      }
      return LeafMeasurement(size: SIMD2(100, 40))
    }
    let style = CompactStyle(display: .custom)
    let child = NodeDescriptor(
      id: 2, style: style, customLayout: childBox,
      children: [NodeDescriptor(id: 3), NodeDescriptor(id: 4)]
    )
    let root = NodeDescriptor(id: 1, style: style, customLayout: parentBox, children: [child])
    _ = session.buildCommit(root: root, viewport: SIMD2(200, 100), at: 0)
    #expect(!session.isCustomChildHidden(3))
    #expect(session.isCustomChildHidden(4))
  }
}
