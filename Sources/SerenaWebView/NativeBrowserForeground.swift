internal import SerenaHostSPI
internal import SerenaLayout

#if os(Linux) || os(Windows)
  private import CSerenaWebView
#endif

extension WebViewSurface: NativeChildCompositor {
  func compose(
    _ regions: [FrontChromeRegion], over placement: NativeSurfacePlacement,
    for handle: EmbeddedSurfaceHandle
  ) {
    guard let resource, resource.handle == handle,
      let browser = resource.driver as? any NativeBrowserDriver
    else { return }
    withExtendedLifetime(resource) {
      browser.browser.lease(handle)?.compose(regions, over: placement)
    }
  }
}

/// Convert a clipped rounded foreground into horizontal bands local to the native window.
/// Using identical bands for drawing and input avoids swallowing clicks near pill corners.
internal enum BrowserForeground {
  internal struct Band: Equatable {
    let x: Int32
    let y: Int32
    let width: Int32
    var height: Int32
  }

  internal static func dimension(_ value: Float) -> Int32 {
    guard value.isFinite else { return 0 }
    return Int32(min(max(value.rounded(), -1_048_576), 1_048_576))
  }

  internal static func bands(
    for regions: [FrontChromeRegion], over frame: LayoutRect
  ) -> [Band] {
    var bands: [Band] = []
    for region in regions where region.opacity > 0 {
      let rect = region.rect
      let clip = region.clip
      let top = max(frame.y, clip.y, rect.y)
      let bottom = min(frame.y + frame.height, clip.y + clip.height, rect.y + rect.height)
      let left = max(frame.x, clip.x, rect.x)
      let right = min(frame.x + frame.width, clip.x + clip.width, rect.x + rect.width)
      guard top < bottom, left < right else { continue }
      let radius = max(0, min(region.radius, rect.width * 0.5, rect.height * 0.5))
      let start = dimension(top)
      let end = dimension(bottom)
      guard end > start else { continue }
      for row in start..<end {
        let y = Float(row) + 0.5
        let dy = max(0, rect.y + radius - y, y - (rect.y + rect.height - radius))
        let inset = radius - max(0, radius * radius - dy * dy).squareRoot()
        let x = dimension(max(left, rect.x + inset))
        let width = dimension(min(right, rect.x + rect.width - inset)) - x
        guard width > 0 else { continue }
        let localX = x - dimension(frame.x)
        let localY = row - dimension(frame.y)
        if let last = bands.last, last.x == localX, last.width == width,
          last.y + last.height == localY
        {
          bands[bands.count - 1].height += 1
        } else {
          bands.append(.init(x: localX, y: localY, width: width, height: 1))
        }
      }
    }
    return bands
  }
}

extension NativeBrowserLease {
  #if os(Linux) || os(Windows)
    func contains(x: Int32, y: Int32) -> Bool {
      unsafe serena_web_contains(OpaquePointer(bitPattern: address), x, y)
    }
  #endif

  func compose(_ regions: [FrontChromeRegion], over placement: NativeSurfacePlacement) {
    #if os(Linux) || os(Windows)
      let frame = placement.clipRect
      let bands = BrowserForeground.bands(for: regions, over: frame).map {
        SerenaWebBand(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
      }
      unsafe serena_web_compose(
        OpaquePointer(bitPattern: address), BrowserForeground.dimension(frame.width),
        BrowserForeground.dimension(frame.height), bands, bands.count
      )
    #endif
  }
}
