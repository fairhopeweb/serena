import SerenaHostSPI
import Testing

@testable import SerenaHost

@Suite("Phase 39 Review Blocker Regressions (SerenaHost)")
struct Phase39DesktopShellRegressionTests {
  @Test("B4: FileDialogFilter strips control characters from filter labels")
  func fileDialogFilterSanitizesControlChars() {
    let hostileFilter = FileDialogFilter(
      name: "Docs | *.sh\n\r\u{0007}\u{007F}",
      extensions: ["txt", "md"]
    )
    #expect(!hostileFilter.name.contains("\n"))
    #expect(!hostileFilter.name.contains("\r"))
    #expect(!hostileFilter.name.contains("\u{0007}"))
    #expect(!hostileFilter.name.contains("\u{007F}"))
  }
}

extension SDL3LiveIntegrationTests {
  #if BundledSDL3
    @Test("B5: Bundled SDL3 resolves SDL_SetWindowFullscreen symbol non-nil")
    func bundledSDL3ResolvesSetWindowFullscreen() throws {
      #expect(SDL3LibraryBox.isBundledStaticAvailable)
      let driver = try SDL3Driver.acquire(videoDriverOverride: "dummy")
      defer { driver.release() }
      #expect(unsafe driver.procs.setWindowFullscreen != nil)
    }
  #endif
}
