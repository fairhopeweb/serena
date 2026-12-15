#if os(macOS)
  internal import AppKit
  internal import SerenaCore
  internal import SerenaHostSPI
  private import SerenaLayout

  /// All responder checks run in the window's event loop. The only synchronous key
  /// decision uses a value snapshot of registered chords. Actions are delivered in order
  /// through the same sample queue as scroll, modifier and focus transitions.
  @safe
  @MainActor
  internal final class MacNativeSurfaceInput {
    var placements: [NativeSurfacePlacement] = []
    var matches: (@Sendable (KeyEvent) -> Bool)?
    private var latch = StateMachineRunner<NativeScrollLatch>(initialState: .init())
    private var observers: [any NSObjectProtocol] = []
    private var swallowedKeys: Set<UInt16> = []
    private var chromeCapture: PointerButton?
    private(set) var hasFocusedChild = false

    func observe(_ window: NSWindow, check: @escaping @MainActor @Sendable () -> Void) {
      let observer = NotificationCenter.default.addObserver(
        forName: NSWindow.didUpdateNotification, object: window, queue: nil
      ) { _ in MainActor.assumeIsolated { check() } }
      observers.append(observer)
    }

    func observePanel(_ panel: NSPanel, send: @escaping @Sendable (Bool) -> Void) {
      for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
        let focused = name == NSWindow.didBecomeKeyNotification
        let observer = NotificationCenter.default.addObserver(
          forName: name, object: panel, queue: nil
        ) { _ in send(focused) }
        observers.append(observer)
      }
    }

    func uninstall() {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
      observers.removeAll()
      matches = nil
      placements.removeAll()
    }

    func refreshFocus(in window: NSWindow) -> Bool {
      let hadFocus = hasFocusedChild
      hasFocusedChild = false
      guard let content = window.contentView,
        let responder = window.firstResponder as? NSView,
        let child = root(of: responder, in: content)
      else { return false }
      let frame = child.frame
      let y = content.isFlipped ? frame.minY : content.bounds.maxY - frame.maxY
      let logical = NSRect(x: frame.minX, y: y, width: frame.width, height: frame.height)
      hasFocusedChild = placements.contains { placement in
        let rect = placement.clipRect
        return placement.isEffectivelyVisible
          && logical.intersects(
            NSRect(
              x: CGFloat(rect.x), y: CGFloat(rect.y),
              width: CGFloat(rect.width), height: CGFloat(rect.height)))
      }
      return hasFocusedChild && !hadFocus
    }

    /// The overlay is a sibling of the SDL Metal view. Route its pointer stream directly
    /// into Serena and consume each native event once, including drags outside the pill.
    func chromePointer(
      _ event: NSEvent, in window: NSWindow, modifiers: KeyModifiers
    ) -> PointerEvent? {
      guard let content = window.contentView else { return nil }
      let phase: PointerPhase
      switch event.type {
      case .leftMouseDown, .rightMouseDown, .otherMouseDown: phase = .down
      case .leftMouseUp, .rightMouseUp, .otherMouseUp: phase = .up
      default: phase = .moved
      }
      let button = PointerButton(rawValue: UInt8(clamping: event.buttonNumber))
      if phase == .down || event.type == .mouseMoved {
        if phase == .down { chromeCapture = nil }
        guard !placements.isEmpty else { return nil }
        let hit = hitView(event, in: content)
        if phase == .down && hasFocusedChild,
          hit.map({ root(of: $0, in: content) == nil }) ?? true
        {
          if !window.makeFirstResponder(content) { window.makeFirstResponder(nil) }
          hasFocusedChild = false
        }
        guard hit is FrontChromeOverlay else { return nil }
        if phase == .down { chromeCapture = button }
      } else {
        guard let button, chromeCapture == button else { return nil }
        if phase == .up { chromeCapture = nil }
      }
      let local = content.convert(event.locationInWindow, from: nil)
      let y = content.isFlipped ? local.y : content.bounds.maxY - local.y
      return PointerEvent(
        position: SIMD2(Float(local.x), Float(y)), button: event.type == .mouseMoved ? nil : button,
        phase: phase, clickCount: phase == .moved ? 0 : event.clickCount, modifiers: modifiers,
        timestamp: event.timestamp
      )
    }

    private func hitView(_ event: NSEvent, in content: NSView) -> NSView? {
      // NSView.hitTest takes a point in the receiver's superview, even in a flipped hierarchy.
      let point =
        unsafe content.superview?.convert(event.locationInWindow, from: nil)
        ?? event.locationInWindow
      return content.hitTest(point)
    }

    private func root(of view: NSView, in content: NSView) -> NSView? {
      var root = view
      while let parent = unsafe root.superview {
        if parent === content {
          return root is FrontChromeOverlay ? nil : root
        }
        root = parent
      }
      return nil
    }

    func route(_ event: NSEvent, sample: MacScrollSample, in window: NSWindow)
      -> NativeScrollLatch.Owner
    {
      var hit = NativeScrollLatch.Owner.parent
      if latch.state.needsHit(sample), let content = window.contentView,
        let target = hitView(event, in: content), root(of: target, in: content) != nil,
        let placement = placements.last(where: {
          let clip = $0.clipRect
          return $0.isEffectivelyVisible && sample.x >= clip.x && sample.y >= clip.y
            && sample.x < clip.x + clip.width && sample.y < clip.y + clip.height
        })
      {
        hit = .undecided(Self.edges(at: target, placement: placement))
      }
      var result = hit
      latch.send(.init(sample: sample, hit: hit)) { result = $0 }
      return result
    }

    private static func edges(at view: NSView, placement: NativeSurfacePlacement)
      -> NativeScrollLatch.Edges
    {
      var edges: NativeScrollLatch.Edges = []
      if placement.passesHorizontalEdges { edges.formUnion([.left, .right]) }
      if placement.passesVerticalEdges { edges.formUnion([.top, .bottom]) }
      guard !edges.isEmpty else { return [] }
      var current: NSView? = view
      while let node = current {
        if let scroll = node as? NSScrollView, let document = scroll.documentView {
          let visible = scroll.documentVisibleRect
          let bounds = document.bounds
          if visible.minX > bounds.minX { edges.remove(.left) }
          if visible.maxX < bounds.maxX { edges.remove(.right) }
          if visible.minY > bounds.minY { edges.remove(document.isFlipped ? .top : .bottom) }
          if visible.maxY < bounds.maxY { edges.remove(document.isFlipped ? .bottom : .top) }
        }
        current = unsafe node.superview
      }
      return edges
    }

    func intercept(
      _ event: NSEvent, in window: NSWindow, modifiers: KeyModifiers,
      emit: (MacInputSample) -> Void
    ) -> Bool {
      if event.type == .keyUp { return swallowedKeys.remove(event.keyCode) != nil }
      guard hasFocusedChild, let matches,
        (window.firstResponder as? any NSTextInputClient)?.hasMarkedText() != true
      else { return false }
      let text = event.characters(byApplyingModifiers: [])
      let code = Self.keyCode(event, text: text)
      let key = KeyEvent(
        code: code, unshiftedCharacter: text, modifiers: modifiers,
        isRepeat: event.isARepeat, timestamp: event.timestamp
      )
      guard matches(key) else { return false }
      swallowedKeys.insert(event.keyCode)
      emit(
        .shortcut(
          code, text?.unicodeScalars.first?.value ?? 0, modifiers,
          key.isRepeat, key.timestamp))
      return true
    }

    private static func keyCode(_ event: NSEvent, text: String?) -> KeyCode {
      switch event.keyCode {
      case 76: return .numpadEnter
      case 69: return .numpadPlus
      case 78: return .numpadMinus
      case 67: return .numpadMultiply
      case 75: return .numpadDivide
      case 65: return .numpadDecimal
      case 48: return .tab
      case 36: return .enter
      default: break
      }
      guard let text, let character = text.first else { return .unknown }
      return KeyCode.printable(character)
        ?? KeyCode.allCases.first(where: { $0.menuCharacter == text }) ?? .unknown
    }
  }
#endif
