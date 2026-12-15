#if os(macOS)
  internal import AppKit
  private import QuartzCore
  internal import SerenaCore
  internal import SerenaLayout

  /// Non-key, in-window foreground. The material views sample their live siblings. An
  /// independent transparent drawable carries the ordinary Serena controls, glyphs and caret.
  @MainActor
  internal final class FrontChromeOverlay: NSView {
    private let foreground = NSView()
    private let metal = CAMetalLayer()
    private var glass: [Glass] = []
    private var regions: [FrontChromeRegion] = []
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    var handle: NativeSurfaceHandle { MacThread0Trampoline.passUnretainedHandle(metal) }

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      autoresizingMask = [.width, .height]
      metal.isOpaque = false
      foreground.layer = metal
      foreground.wantsLayer = true
      foreground.frame = bounds
      foreground.autoresizingMask = [.width, .height]
      addSubview(foreground)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let local = unsafe convert(point, from: superview)
      guard !isHidden, bounds.contains(local) else { return nil }
      for region in regions where region.input && region.opacity > 0 {
        let frame = Self.rect(region.rect)
        guard frame.contains(local), Self.rect(region.clip).contains(local) else { continue }
        let r = min(CGFloat(region.radius), min(frame.width, frame.height) * 0.5)
        if r <= 0 || NSBezierPath(roundedRect: frame, xRadius: r, yRadius: r).contains(local) {
          return self
        }
      }
      return nil
    }

    override func mouseDown(with event: NSEvent) {
      if let content = unsafe window?.contentView { _ = unsafe window?.makeFirstResponder(content) }
      super.mouseDown(with: event)
    }

    func apply(_ regions: [FrontChromeRegion], to content: NSView) {
      self.regions = regions
      guard !regions.isEmpty else {
        removeFromSuperview()
        glass.removeAll()
        for child in subviews where child !== foreground { child.removeFromSuperview() }
        return
      }
      ensureOnTop(in: content)
      var index = 0
      for region in regions where region.glass {
        if index == glass.count {
          let clip = Glass()
          glass.append(clip)
          addSubview(clip, positioned: .below, relativeTo: foreground)
        }
        glass[index].update(region)
        index += 1
      }
      while glass.count > index { glass.removeLast().removeFromSuperview() }
    }

    func ensureOnTop(in content: NSView) {
      guard !regions.isEmpty else { return }
      if content.subviews.last !== self {
        frame = content.bounds
        content.addSubview(self, positioned: .above, relativeTo: nil)
      }
    }

    private static func rect(_ value: LayoutRect) -> NSRect {
      NSRect(
        x: CGFloat(value.x), y: CGFloat(value.y), width: CGFloat(value.width),
        height: CGFloat(value.height))
    }

    private final class Glass: NSView {
      private let material = NSGlassEffectView()
      override var isFlipped: Bool { true }

      init() {
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(material)
      }

      required init?(coder: NSCoder) { nil }

      func update(_ region: FrontChromeRegion) {
        let full = FrontChromeOverlay.rect(region.rect)
        let visible = full.intersection(FrontChromeOverlay.rect(region.clip))
        isHidden = visible.isNull || visible.isEmpty
        guard !isHidden else { return }
        frame = visible
        material.frame = full.offsetBy(dx: -visible.minX, dy: -visible.minY)
        material.cornerRadius = CGFloat(region.radius)
        material.alphaValue = CGFloat(region.opacity)
      }
    }
  }
#endif
