#if os(macOS)
  import CSDL3
  import SerenaHostSPI
  import Testing

  @testable import SerenaHost

  /// Exercise the actual SDL event queue. Keep the text pointer alive until SDL has
  /// dispatched the event and Serena's decoder has copied it.
  @MainActor
  enum NativeSurfaceInputSpike {
    private static func pushText(
      _ text: String, to host: SDL3WindowHost, then read: () throws -> [HostEvent]
    ) throws -> [HostEvent] {
      let lease = try #require(host.beginEventPump())
      defer { host.endEventPump() }
      return try text.withCString { pointer in
        var event = unsafe SerenaSDLEvent()
        unsafe event.text = SerenaSDLTextInputEvent(
          type: UInt32(SERENA_SDL_EVENT_TEXT_INPUT), reserved: 0,
          timestamp: 0, windowID: lease.windowID, text: pointer)
        let accepted = unsafe lease.driver.procs.pushEvent(&event)
        try #require(accepted)
        return try read()
      }
    }

    static func enteringChild(
      _ host: SDL3WindowHost, click: () throws -> Void
    ) throws -> [HostEvent] {
      let events = try pushText("before", to: host) {
        try click()
        return host.pollEvents()
      }
      let relevant: [String] = events.compactMap {
        switch $0 {
        case .ime(.commit(let text, _)): text
        case .nativeSurfaceFocused: "child"
        default: nil
        }
      }
      #expect(relevant == ["before", "child"])
      return events
    }

    static func leavingChild(
      _ host: SDL3WindowHost, click: () throws -> Void
    ) throws -> [HostEvent] {
      let accepted = host.pushSDLEvent(
        .key(windowID: host.sdlWindowID, scancode: 4, key: 97, down: true))
      try #require(accepted)
      let events = try pushText("child", to: host) {
        try click()
        // The desktop worker starts a fresh text session for the inline editor. Keep the
        // entire event sequence in one poll so this still exercises the two focus changes.
        host.startTextInput()
        return try pushText("after", to: host) { host.pollEvents() }
      }
      let relevant: [String] = events.compactMap {
        switch $0 {
        case .ime(.commit(let text, _)): text
        case .key(let key) where key.code == .a: "leaked key"
        case .pointer(let pointer) where pointer.phase == .down: "down"
        case .pointer(let pointer) where pointer.phase == .up: "up"
        default: nil
        }
      }
      #expect(relevant == ["down", "up", "after"])
      return events
    }
  }
#endif
