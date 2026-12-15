#if os(Windows) && canImport(Dispatch)
  private import SerenaHostSPI
  private import SerenaMainLoop

  extension DesktopLifecycle {
    /// During handoff, leave pending native messages for the new SDL pump on the next turn.
    func finishWindowsMessages() {
      guard let owner = mainLoop as? MainLoopOwner else { return }
      let usingSDL = pumpTarget?.host.videoDriverName == "windows"
      if owner.finishWindowsMessages(hasNativePump: usingSDL) {
        controller.requestStop()
      }
    }
  }
#endif
