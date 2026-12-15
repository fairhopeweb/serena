import CSDL3
import SerenaHostSPI
import Testing

@testable import SerenaHost

@Suite("SDL3 clipboard ownership and representation lifetime")
struct SDL3ClipboardPublicationTests {
  enum Failure: Sendable, CaseIterable {
    case inlineCleanup
    case installedUntilClear
    case neverInstalled
  }

  @Test("A failed setter always retires the offer exactly once", arguments: Failure.allCases)
  func failedSetter(_ failure: Failure) {
    var clearCount = 0
    var cleanup: (() -> Void)?
    var request: (() -> Int)?
    weak var owner: SDL3ClipboardOffer?
    do {
      let offer = SDL3ClipboardOffer(.init(representations: [.png: [1, 2, 3]]))
      owner = offer
      let installed = unsafe offer.install(
        set: { data, release, context, _ in
          let bits = UInt(bitPattern: context)
          cleanup = { unsafe release(UnsafeMutableRawPointer(bitPattern: bits)) }
          request = {
            var count = -1
            _ = "image/png".withCString { name in
              unsafe data(UnsafeMutableRawPointer(bitPattern: bits), name, &count)
            }
            return count
          }
          if failure == .inlineCleanup { cleanup?() }
          return false
        },
        clear: {
          clearCount += 1
          if failure == .installedUntilClear {
            #expect(request?() == 3)
            cleanup?()
          }
        }
      )
      #expect(!installed)
    }
    #expect(clearCount == (failure == .inlineCleanup ? 0 : 1))
    #expect(owner == nil)
    // A platform retaining callbacks past a failed clear must not access a dead context.
    #expect(request?() == 0)
    cleanup?()
  }

  @Test("A new offer invalidates deferred bytes even when MIME names and text match")
  func replacementInvalidatesImages() {
    var old = ClipboardPayload.plainText("caption")
    old.set([1, 2], for: .png)
    old.set([3], for: .gif)
    let clipboard = SDL3Clipboard(initial: old, onWake: {})
    let metadata = ClipboardSnapshot(payload: .plainText("caption"), types: old.availableTypes)
    clipboard.refreshFromOS(offerChanged: true) { metadata }
    #expect(clipboard.read() == metadata.payload)
    #expect(clipboard.availableTypes() == old.availableTypes)
    #expect(clipboard.changeCount == 1)
    clipboard.refreshFromOS(offerChanged: true) { metadata }
    #expect(clipboard.changeCount == 2)
    var replacement = old
    replacement.set([4], for: .png)
    replacement.set([5, 6], for: .gif)
    clipboard.refreshFromOS { .init(payload: replacement) }
    #expect(clipboard.read() == replacement)
  }

  @Test("A lightweight refresh of a known revision keeps its materialized image")
  func sameRevisionPreservesImages() {
    let image = ClipboardPayload(representations: [.png: [1, 2, 3]])
    let clipboard = SDL3Clipboard {}
    clipboard.refreshFromOS { .init(payload: image, revision: 12) }
    let originalCount = clipboard.changeCount
    clipboard.refreshFromOS(offerChanged: true) {
      .init(payload: .init(), types: [.png], revision: 12)
    }
    #expect(clipboard.changeCount == originalCount)
    #expect(clipboard.read() == image)
    clipboard.refreshFromOS { .init(payload: .init(), types: [.png], revision: 13) }
    #expect(clipboard.read().isEmpty)
    #expect(clipboard.changeCount == originalCount + 1)
  }
}
