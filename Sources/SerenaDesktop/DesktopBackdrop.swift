private import SerenaCore
private import SerenaHost
internal import SerenaHostSPI
internal import SerenaUI
private import Synchronization

/// Thread 0 installs a requested material before the app can publish its transparent scene.
/// The app consumes the matching clear color and alpha mode as part of one scene commit.
internal final class DesktopBackdrop: Sendable {
  private struct Request: Sendable, Equatable {
    var material: BehindWindowMaterial = .none
    var mask: BackdropMask?
    var reduced = false
    var transparentWithoutMaterial = false
    var radius: Float = 0

    static func sanitized(_ material: BehindWindowMaterial) -> BehindWindowMaterial {
      guard case .glass(let style, let tint?) = material else { return material }
      guard tint.red.isFinite, tint.green.isFinite, tint.blue.isFinite, tint.alpha.isFinite else {
        return .glass(style: style)
      }
      return material
    }

    var transparent: Bool {
      material == .none ? transparentWithoutMaterial : !reduced
    }

    func resolve(installed: Bool) -> Surface {
      if material != .none && (reduced || !installed) {
        let tint: Color?
        if case .glass(_, let color) = material { tint = color } else { tint = nil }
        return Surface(transparent: false, tint: tint ?? .clear)
      }
      return Surface(transparent: transparent, tint: nil)
    }
  }

  private struct Surface: Sendable {
    let transparent: Bool
    let tint: Color?
  }

  private enum Installation: Sendable {
    case pending
    case applying
    case installed(Request, Surface)
  }

  private struct State: Sendable {
    var requested = Request()
    var installation = Installation.pending

    var current: Surface? {
      if case .installed(let request, let surface) = installation, request == requested {
        return surface
      }
      return nil
    }
    var scheduleTrackingUpdate: (@Sendable () -> Void)?
  }

  private let storage: Mutex<State>
  private let wake: (any WindowWakeHandle)?
  private let channel: DesktopAppWorkChannel?

  init(
    descriptor: WindowSceneDescriptor? = nil,
    reduced: Bool = false, wake: (any WindowWakeHandle)? = nil,
    channel: DesktopAppWorkChannel? = nil
  ) {
    var state = State()
    if let descriptor {
      let material = Request.sanitized(descriptor.behindWindowMaterial)
      let radius = descriptor.overlaySpec?.cornerRadius ?? 0
      state.requested = Request(
        material: material, mask: descriptor.backdropMask, reduced: reduced,
        transparentWithoutMaterial: descriptor.transparent
          && (descriptor.isOverlayPanel || material == .none),
        radius: radius.isFinite ? max(radius, 0) : 0
      )
    }
    if state.requested.material == .none {
      state.installation = .installed(state.requested, state.requested.resolve(installed: true))
    }
    storage = Mutex(state)
    self.wake = wake
    self.channel = channel
  }

  var initialTransparency: Bool { storage.withLock { $0.current?.transparent ?? false } }

  var hasPending: Bool {
    storage.withLock { state in
      guard state.current == nil else { return false }
      if case .applying = state.installation { return false }
      return true
    }
  }

  func request(_ material: BehindWindowMaterial, mask: BackdropMask?) {
    storage.withLock {
      $0.requested.material = Request.sanitized(material)
      $0.requested.mask = mask
    }
    notify()
  }

  func setReduced(_ reduced: Bool) {
    let changed = storage.withLock { state in
      let current = state.current
      state.requested.reduced = reduced
      if state.requested.material == .none, let current {
        state.installation = .installed(state.requested, current)
        return false
      }
      return true
    }
    if changed { notify() }
  }

  private func notify() {
    let (current, schedule) = storage.withLock {
      ($0.current != nil, $0.scheduleTrackingUpdate)
    }
    if current {
      channel?.signalDirty()
    } else {
      schedule?()
      wake?.wake()
    }
  }

  /// The SDL pump can be inside a modal tracking loop until mouse-up. Also schedule native
  /// updates in common run loop modes so a live resize need not finish before a style change.
  func install(on host: any LiveWindowHost) {
    #if os(macOS)
      if let sdl = host as? SDL3WindowHost, sdl.videoDriverName == "cocoa" {
        storage.withLock {
          $0.scheduleTrackingUpdate = { [weak self, weak sdl] in
            sdl?.scheduleWindowUpdate { [weak self] window in self?.applyPending(on: window) }
          }
        }
      }
    #endif
    applyPending(on: host)
  }

  func applyPending(on host: any LiveWindowHost) {
    // Permit one synchronous correction for a reversal inside the native call. A burst
    // of additional changes yields to the pump instead of trapping Thread 0 in a loop.
    for _ in 0..<2 {
      guard
        let request = storage.withLock({ state -> Request? in
          guard state.current == nil else { return nil }
          if case .applying = state.installation { return nil }
          state.installation = .applying
          return state.requested
        })
      else { return }
      let success = host.setBehindWindowMaterial(
        request.reduced ? .none : request.material, cornerRadius: request.radius,
        mask: request.mask, transparent: request.transparent)
      let current = storage.withLock { state in
        guard state.requested == request else {
          state.installation = .pending
          return false
        }
        state.installation = .installed(request, request.resolve(installed: success))
        return true
      }
      if current {
        channel?.signalDirty()
        return
      }
    }
    wake?.wake()
  }

  @AppActor
  @discardableResult
  func consume(on host: SerenaAppHost<AnyView>) -> Bool {
    guard let ready = storage.withLock({ $0.current }) else { return false }
    host.setWindowSurface(transparent: ready.transparent, tint: ready.tint)
    return true
  }
}
