import SerenaA11y
import SerenaCore
import SerenaLayout
import SerenaRuntime
import SerenaUI
import Testing

@Suite("StylePatch Copy-on-Write Storage")
struct StylePatchCoWTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("StylePatch and Optional<StylePatch> occupy a single pointer word")
  func singlePointerSizeLayout() {
    #expect(MemoryLayout<StylePatch>.size == MemoryLayout<AnyObject>.size)
    #expect(MemoryLayout<StylePatch>.size <= 16)
    #expect(MemoryLayout<StylePatch?>.size == MemoryLayout<AnyObject>.size)
  }

  @Test("Mutating copied StylePatch preserves CoW value semantics across all field groups")
  @AppActor
  func copyOnWriteValueSemantics() {
    var originalPressCount = 0
    var copyPressCount = 0
    var originalIncrementCount = 0
    var copyIncrementCount = 0

    var original = StylePatch()
    original.layout.width = .points(120)
    original.visual.background = .white
    original.visual.opacity = 0.75
    original.gridColumns = [.fr(1)]
    original.label = "Original"
    original.layoutPriority = 1.0
    original.onPress = { originalPressCount += 1 }
    original.onIncrement = { originalIncrementCount += 1 }
    original.assigned.formUnion([.width, .background, .opacity, .gridTemplate, .label, .onPress])

    var copy = original
    copy.layout.width = .points(240)
    copy.visual.background = .black
    copy.visual.opacity = 0.25
    copy.gridColumns.append(.points(40))
    copy.label = "Copy"
    copy.layoutPriority = 5.0
    copy.onPress = { copyPressCount += 1 }
    copy.onIncrement = { copyIncrementCount += 1 }
    copy.assigned.insert(.height)

    #expect(original.layout.width == .points(120))
    #expect(copy.layout.width == .points(240))
    #expect(original.visual.background == .white)
    #expect(copy.visual.background == .black)
    #expect(original.visual.opacity == 0.75)
    #expect(copy.visual.opacity == 0.25)
    #expect(original.gridColumns.count == 1)
    #expect(copy.gridColumns.count == 2)
    #expect(original.label == "Original")
    #expect(copy.label == "Copy")
    #expect(original.layoutPriority == 1.0)
    #expect(copy.layoutPriority == 5.0)
    #expect(!original.assigned.contains(.height))
    #expect(copy.assigned.contains(.height))

    original.onPress?()
    copy.onPress?()
    original.onIncrement?()
    copy.onIncrement?()
    #expect(originalPressCount == 1)
    #expect(copyPressCount == 1)
    #expect(originalIncrementCount == 1)
    #expect(copyIncrementCount == 1)
  }

  @Test("merged(with:) preserves CoW isolation, empty fast path, and extra handlers")
  @AppActor
  func mergedCopyOnWriteAndExtraFields() {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.width = .points(100)
    base.role = .button
    base.label = "Base"

    // Merging an empty overlay preserves unassigned base defaults and stays CoW-isolated.
    var mergedEmpty = base.merged(with: StylePatch())
    mergedEmpty.label = "MutatedEmpty"
    #expect(base.label == "Base")
    #expect(mergedEmpty.label == "MutatedEmpty")

    var extraInvocations = 0
    let extraOnlyOverlay = StylePatch(
      onIncrement: { extraInvocations += 1 },
      layoutPriority: 3.0
    )
    #expect(extraOnlyOverlay.assigned == [.onIncrement, .layoutPriority])

    var mergedExtra = base.merged(with: extraOnlyOverlay)
    #expect(mergedExtra.layout.width == .points(100))
    #expect(mergedExtra.role == .button)
    #expect(mergedExtra.layoutPriority == 3.0)
    mergedExtra.onIncrement?()
    #expect(extraInvocations == 1)

    // Mutating merged result must not mutate either input patch.
    mergedExtra.layout.width = .points(300)
    mergedExtra.layoutPriority = 9.0
    #expect(base.layout.width == .points(100))
    #expect(base.layoutPriority == nil)
    #expect(extraOnlyOverlay.layoutPriority == 3.0)
  }
}
