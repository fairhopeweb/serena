import SerenaCore
import SerenaHostSPI
import SerenaLayout
import Testing

@testable import SerenaWebView

@Suite("Native browser foreground compositor")
struct NativeBrowserForegroundTests {
  @Test("Clipped round pills keep corner pixels and hits in the browser")
  func bands() {
    let frame = LayoutRect(x: 20, y: 10, width: 90, height: 40)
    let pill = FrontChromeRegion(
      rect: .init(x: 40, y: 12, width: 40, height: 10),
      clip: frame, radius: 5, opacity: 1, glass: true, input: true
    )
    let bands = BrowserForeground.bands(for: [pill], over: frame)
    #expect(bands.first?.y == 2)
    #expect(bands.first?.x == 23)
    #expect(bands.last?.width == 34)
    #expect(bands.contains { $0.width == 40 && $0.x == 20 })
    #expect(bands.reduce(0) { $0 + $1.height } == 10)
    let clipped = FrontChromeRegion(
      rect: .init(x: 12, y: 6, width: 40, height: 40),
      clip: .init(x: 14, y: 16, width: 60, height: 6),
      radius: 0, opacity: 1, glass: false, input: true
    )
    #expect(
      BrowserForeground.bands(for: [clipped], over: frame) == [
        .init(x: 0, y: 6, width: 32, height: 6)
      ])
    #expect(BrowserForeground.bands(for: [pill], over: .zero).isEmpty)
    #expect(BrowserForeground.bands(for: [], over: frame).isEmpty)
  }

  #if os(Windows)
    @Test("An invalid HWND identifies the failing Win32 operation and HRESULT")
    func invalidWindow() {
      do {
        _ = try NativeBrowserLease(
          target: .win32(hinstance: .init(bitPattern: 0), hwnd: .init(bitPattern: UInt.max)),
          configuration: .init(), wake: nil
        )
        Issue.record("Accepted an invalid HWND")
      } catch {
        #expect(error.description.contains("GetWindowThreadProcessId"))
        #expect(error.description.contains("HRESULT 0x"))
      }
    }
  #endif
}
