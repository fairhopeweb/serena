import AppKit
import Metal
import QuartzCore
import SwiftUI

/// Hosts a SwiftUI root view in a real headless macOS NSWindow + NSHostingView,
/// plus optional offscreen Metal CARenderer verification for 2x GPU rasterization.
@MainActor
final class HeadlessSwiftUIHost<Content: View> {
  let window: NSWindow
  let hostingView: NSHostingView<Content>
  let viewportSize: CGSize
  let scaleFactor: CGFloat

  private var metalDevice: (any MTLDevice)?
  private var metalQueue: (any MTLCommandQueue)?
  private var offscreenTexture: (any MTLTexture)?
  private var caRenderer: CARenderer?
  private var renderTime: CFTimeInterval = 0.0

  init(
    width: CGFloat,
    height: CGFloat,
    scaleFactor: CGFloat = 2.0,
    enableOffscreenMetal: Bool = false,
    rootView: Content
  ) {
    Self.bootstrapApplication()
    self.viewportSize = CGSize(width: width, height: height)
    self.scaleFactor = scaleFactor

    let rect = NSRect(x: 0, y: 0, width: width, height: height)
    let win = NSWindow(
      contentRect: rect,
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    win.isReleasedWhenClosed = false
    win.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
    win.isOpaque = true
    win.hasShadow = false
    win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))

    let hosting = NSHostingView(rootView: rootView)
    hosting.frame = rect
    hosting.wantsLayer = true
    hosting.layer?.contentsScale = scaleFactor
    hosting.autoresizingMask = [.width, .height]

    win.contentView = hosting
    win.orderBack(nil)

    self.window = win
    self.hostingView = hosting

    if enableOffscreenMetal {
      setupOffscreenMetalRenderer()
    }
  }

  static func bootstrapApplication() {
    let app = NSApplication.shared
    if app.activationPolicy() != .prohibited {
      app.setActivationPolicy(.prohibited)
    }
    if !app.isRunning {
      app.finishLaunching()
    }
  }

  /// Drains pending Observation/SwiftUI updates on the main RunLoop and flushes
  /// AppKit layout, CoreAnimation display, and transaction commits without
  /// forcing full-tree re-layout on unchanged subtrees.
  func flushFrame(forceInitialLayout: Bool = false) {
    drainRunLoop()

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    if forceInitialLayout {
      hostingView.needsLayout = true
      hostingView.needsDisplay = true
    }
    hostingView.layoutSubtreeIfNeeded()
    hostingView.displayIfNeeded()
    window.displayIfNeeded()

    CATransaction.commit()
    CATransaction.flush()

    drainRunLoop()

    if forceInitialLayout {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      hostingView.layoutSubtreeIfNeeded()
      hostingView.displayIfNeeded()
      window.display()
      CATransaction.commit()
      CATransaction.flush()
    }
  }

  /// Flushes SwiftUI layout + layer display, then executes a real 2x Metal GPU
  /// rasterization pass into a full 2x MTLTexture via CARenderer and waits for
  /// GPU completion so measured time includes real Metal work.
  func flushAndRenderMetalFrame(forceInitialLayout: Bool = false) {
    flushFrame(forceInitialLayout: forceInitialLayout)

    guard
      let renderer = caRenderer,
      let queue = metalQueue,
      let rootLayer = hostingView.layer
    else {
      return
    }

    let pixelWidth = viewportSize.width * scaleFactor
    let pixelHeight = viewportSize.height * scaleFactor

    let savedTransform = rootLayer.transform
    let savedPosition = rootLayer.position
    let savedAnchor = rootLayer.anchorPoint

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    rootLayer.anchorPoint = .zero
    rootLayer.position = .zero
    rootLayer.transform = CATransform3DMakeScale(scaleFactor, scaleFactor, 1.0)
    CATransaction.commit()

    renderTime += 1.0 / 120.0
    renderer.layer = rootLayer
    renderer.bounds = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
    renderer.beginFrame(atTime: renderTime, timeStamp: nil)
    renderer.addUpdate(renderer.bounds)
    renderer.render()
    renderer.endFrame()

    if let fenceBuffer = queue.makeCommandBuffer() {
      fenceBuffer.commit()
      fenceBuffer.waitUntilCompleted()
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    rootLayer.transform = savedTransform
    rootLayer.position = savedPosition
    rootLayer.anchorPoint = savedAnchor
    CATransaction.commit()
  }

  /// Synchronously rasterizes the hosting view into its 2x bitmap display backing.
  func cacheDisplayBacking() -> NSBitmapImageRep? {
    let bounds = hostingView.bounds
    guard let rep = hostingView.bitmapImageRepForCachingDisplay(in: bounds) else {
      return nil
    }
    hostingView.cacheDisplay(in: bounds, to: rep)
    return rep
  }

  /// Samples pixels from an already-rendered NSBitmapImageRep without re-rendering.
  func sampleBitmapPixels(
    _ rep: NSBitmapImageRep?
  ) -> (nonZero: Int, totalSampled: Int, distinctColors: Int, checksum: UInt64) {
    guard let rep, let data = rep.bitmapData else {
      return (0, 0, 0, 0)
    }
    let totalBytes = rep.bytesPerRow * rep.pixelsHigh
    var nonZero = 0
    var sampled = 0
    var colors: Set<UInt32> = []
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    var idx = 0
    while idx + 3 < totalBytes {
      sampled += 1
      let r = data[idx]
      let g = data[idx + 1]
      let b = data[idx + 2]
      if r != 0 || g != 0 || b != 0 {
        nonZero += 1
      }
      let rgb = UInt32(r) | (UInt32(g) << 8) | (UInt32(b) << 16)
      if colors.count < 512 {
        colors.insert(rgb)
      }
      hash ^= UInt64(rgb)
      hash = hash &* 0x0000_0100_0000_01B3
      idx += 64
    }
    return (nonZero, sampled, colors.count, hash)
  }

  /// Samples the rendered pixels from either the offscreen Metal texture or a
  /// bitmap display capture to verify non-empty and changing visual output.
  func samplePixels() -> (nonZero: Int, totalSampled: Int, distinctColors: Int, checksum: UInt64) {
    if let tex = offscreenTexture {
      let width = tex.width
      let height = tex.height
      let bytesPerRow = width * 4
      var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
      tex.getBytes(
        &pixels,
        bytesPerRow: bytesPerRow,
        from: MTLRegionMake2D(0, 0, width, height),
        mipmapLevel: 0
      )
      var nonZero = 0
      var sampled = 0
      var colors: Set<UInt32> = []
      var hash: UInt64 = 0xCBF2_9CE4_8422_2325
      var idx = 0
      while idx + 3 < pixels.count {
        sampled += 1
        let b = pixels[idx]
        let g = pixels[idx + 1]
        let r = pixels[idx + 2]
        if r != 0 || g != 0 || b != 0 {
          nonZero += 1
        }
        let rgb = UInt32(r) | (UInt32(g) << 8) | (UInt32(b) << 16)
        if colors.count < 512 {
          colors.insert(rgb)
        }
        hash ^= UInt64(rgb)
        hash = hash &* 0x0000_0100_0000_01B3
        idx += 64
      }
      return (nonZero, sampled, colors.count, hash)
    }

    return sampleBitmapPixels(cacheDisplayBacking())
  }

  /// Finds the first embedded NSTableView inside hostingView (for List diagnostics).
  func findEmbeddedTableView() -> NSTableView? {
    Self.findSubview(of: NSTableView.self, in: hostingView)
  }

  private static func findSubview<T: NSView>(of type: T.Type, in view: NSView) -> T? {
    if let match = view as? T {
      return match
    }
    for sub in view.subviews {
      if let match = findSubview(of: type, in: sub) {
        return match
      }
    }
    return nil
  }

  func close() {
    caRenderer = nil
    window.orderOut(nil)
    window.close()
  }

  private func drainRunLoop() {
    var iterations = 0
    while iterations < 32 {
      let result = CFRunLoopRunInMode(.defaultMode, 0.0, true)
      if result != .handledSource {
        break
      }
      iterations += 1
    }
  }

  private func setupOffscreenMetalRenderer() {
    guard
      let device = MTLCreateSystemDefaultDevice(),
      let queue = device.makeCommandQueue()
    else {
      return
    }
    let pixelWidth = Int((viewportSize.width * scaleFactor).rounded())
    let pixelHeight = Int((viewportSize.height * scaleFactor).rounded())
    let desc = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm,
      width: pixelWidth,
      height: pixelHeight,
      mipmapped: false
    )
    desc.usage = [.renderTarget, .shaderRead]
    desc.storageMode = .shared

    guard let texture = device.makeTexture(descriptor: desc) else {
      return
    }

    let options: [String: Any] = [
      kCARendererColorSpace: CGColorSpaceCreateDeviceRGB(),
      kCARendererMetalCommandQueue: queue,
    ]
    let renderer = CARenderer(mtlTexture: texture, options: options)
    renderer.bounds = CGRect(origin: .zero, size: viewportSize)

    self.metalDevice = device
    self.metalQueue = queue
    self.offscreenTexture = texture
    self.caRenderer = renderer
  }
}
