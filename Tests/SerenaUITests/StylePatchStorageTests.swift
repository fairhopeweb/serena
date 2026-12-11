import SerenaMotion
import SerenaRuntime
import Testing

@testable import SerenaUI

@Suite("Sparse style patch storage")
struct StylePatchStorageTests {
  @Test("Empty reads and non-text merges share the default environment without recording writes")
  func sharedTextDefaults() {
    let shared = EnvironmentValues().storageIdentity
    let tracker = EnvironmentWriteTracker()
    EnvironmentValues.$activeWriteTracker.withValue(tracker) {
      let empty = StylePatch()
      #expect(empty.textEnvironment.storageIdentity == shared)
      let labeled = empty.merged(with: StylePatch(label: "Item"))
      let scrolling = labeled.merged(with: StylePatch(scrollEnabled: true))
      #expect(labeled.textEnvironment.storageIdentity == shared)
      #expect(scrolling.textEnvironment.storageIdentity == shared)
    }
    #expect(tracker.takeKeys().isEmpty)
  }

  @Test("Only the selected group allocates, even if the source has data in both groups")
  func lazyGroups() {
    let overlay = StylePatchStorage()
    let target = StylePatchStorage()
    overlay.assigned = [.label, .scroll]
    target.merge(from: overlay)
    #expect(target.assigned == overlay.assigned)
    #expect(target.semanticsBox.current.label == nil)
    #expect(!target.interactionBox.current.scrollEnabled)
    #expect(target.semanticsBox.valueIfAllocated == nil)
    #expect(target.interactionBox.valueIfAllocated == nil)

    overlay.semanticsBox.current.label = "Item"
    overlay.interactionBox.current.scrollEnabled = true
    overlay.assigned = [.label]
    target.merge(from: overlay)
    #expect(target.semanticsBox.valueIfAllocated?.label == "Item")
    #expect(target.interactionBox.valueIfAllocated == nil)

    let scrolling = StylePatchStorage()
    overlay.assigned = [.scroll]
    scrolling.merge(from: overlay)
    #expect(scrolling.interactionBox.valueIfAllocated?.scrollEnabled == true)
    #expect(scrolling.semanticsBox.valueIfAllocated == nil)
    #expect(scrolling.layoutBox.valueIfAllocated == nil)
    #expect(scrolling.visualBox.valueIfAllocated == nil)
  }

  @Test("An unallocated overlay resets only selected fields across a shared patch")
  @AppActor
  func resetAcrossGroups() {
    var calls = 0
    var base = StylePatch(
      scrollEnabled: true, scrollAxisLock: .horizontal, id: "item", label: "Item",
      checked: false, focusable: false, onIncrement: { calls += 1 }
    )
    #expect(base.assigned == [.scroll, .id, .label, .checked, .focusable, .onIncrement])
    base.textEnvironment.lineLimit = 3
    base.assigned.insert(.lineLimit)
    let reset = StylePatch(assigned: [.label, .checked, .scroll, .onIncrement, .lineLimit])
    let result = base.merged(with: reset)
    #expect(result.id == "item")
    #expect(result.focusable == false)
    #expect(result.label == nil)
    #expect(result.checked == nil)
    #expect(!result.scrollEnabled)
    #expect(result.scrollAxisLock == .none)
    #expect(result.onIncrement == nil)
    #expect(result.textEnvironment.lineLimit == nil)
    #expect(base.label == "Item")
    #expect(base.checked == false)
    #expect(base.scrollEnabled)
    #expect(base.scrollAxisLock == .horizontal)
    #expect(base.textEnvironment.lineLimit == 3)
    base.onIncrement?()
    #expect(calls == 1)
  }
}
