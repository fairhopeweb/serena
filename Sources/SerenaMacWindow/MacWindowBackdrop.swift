#if os(macOS)
  private import AppKit
  private import QuartzCore
  package import SerenaCore
  package import SerenaHostSPI

  extension MacOverlayPanel {
    /// A titled window owns its corner clipping. Install the backdrop in the frame view so
    /// the effect extends underneath the traffic lights while leaving the Metal view intact.
    @discardableResult
    package static func setBehindWindowMaterial(
      _ material: BehindWindowMaterial, cornerRadius: Float,
      mask: BackdropMask? = nil, transparent: Bool = true, on window: NativeSurfaceHandle
    ) -> Bool {
      MacThread0Trampoline.runIfMainThread {
        guard let win = MacThread0Trampoline.checkedNSWindow(from: window),
          let content = win.contentView
        else { return false }
        let titled = win.styleMask.contains(.titled)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if titled && material != .none {
          win.styleMask.insert(.fullSizeContentView)
          win.titlebarAppearsTransparent = true
        }
        guard let frame = unsafe content.superview else { return false }
        let parent = titled ? frame : content
        let existing = parent.subviews.first { $0.identifier == backdropViewID }
        win.isOpaque = !transparent
        win.backgroundColor = transparent ? .clear : .windowBackgroundColor
        if material == .none {
          existing?.removeFromSuperview()
          return true
        }
        let radius =
          !titled && cornerRadius.isFinite ? max(0, CGFloat(cornerRadius)) : 0
        let backdrop = makeBackdrop(
          material, existing: existing, bounds: parent.bounds, radius: radius)
        backdrop.identifier = backdropViewID
        backdrop.autoresizingMask = [.width, .height]
        backdrop.frame = parent.bounds
        backdrop.wantsLayer = true
        if let layer = backdrop.layer {
          layer.cornerRadius = radius
          layer.masksToBounds = radius > 0
          layer.mask = mask.map { gradient($0, bounds: layer.bounds) }
        }
        if unsafe backdrop.superview == nil {
          let anchor = titled ? content : findMetalSubview(in: content) ?? content.subviews.first
          parent.addSubview(backdrop, positioned: .below, relativeTo: anchor)
        }
        return true
      } ?? false
    }

    @MainActor
    private static func makeBackdrop(
      _ material: BehindWindowMaterial, existing: NSView?, bounds: NSRect, radius: CGFloat
    ) -> NSView {
      if case .glass(let style, let tint) = material {
        let view = existing as? NSGlassEffectView ?? NSGlassEffectView(frame: bounds)
        if existing !== view { existing?.removeFromSuperview() }
        view.cornerRadius = radius
        view.style = style == .regular ? .regular : .clear
        view.tintColor = tint.map { color in
          let alpha = color.alpha.isFinite ? min(1, max(0, color.alpha)) : 0
          func channel(_ value: Float) -> CGFloat {
            guard alpha > 0, value.isFinite else { return 0 }
            let v = min(1, max(0, value / alpha))
            return CGFloat(v <= 0.0031308 ? 12.92 * v : 1.055 * SerenaMath.pow(v, 1 / 2.4) - 0.055)
          }
          return NSColor(
            srgbRed: channel(color.red), green: channel(color.green), blue: channel(color.blue),
            alpha: CGFloat(alpha))
        }
        return view
      }
      let view = existing as? NSVisualEffectView ?? NSVisualEffectView(frame: bounds)
      if existing !== view { existing?.removeFromSuperview() }
      view.material = mapEffectMaterial(material)
      view.blendingMode = .behindWindow
      view.state = .active
      return view
    }

    @MainActor
    private static func gradient(_ mask: BackdropMask, bounds: CGRect) -> CAGradientLayer {
      let layer = CAGradientLayer()
      layer.frame = bounds
      layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
      layer.type = .radial
      layer.startPoint = CGPoint(x: CGFloat(mask.center.x), y: CGFloat(mask.center.y))
      let edge = mask.center + mask.radius
      layer.endPoint = CGPoint(x: CGFloat(edge.x), y: CGFloat(edge.y))
      layer.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
      layer.locations = [0, NSNumber(value: mask.innerRadius), 1]
      return layer
    }
  }
#endif
