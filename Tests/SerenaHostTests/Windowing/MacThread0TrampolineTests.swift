#if os(macOS)
  #if canImport(FoundationEssentials)
    import FoundationEssentials
  #else
    import Foundation
  #endif
  import SerenaMacWindow
  import Testing

  @Suite("macOS Thread-0 callbacks")
  struct MacThread0TrampolineTests {
    @Test("Both entry points run inline on the main thread")
    @MainActor
    func mainThreadRunsInline() {
      let result = MacThread0Trampoline.runIfMainThread { Thread.isMainThread }
      #expect(result == true)
      var calls = 0
      MacThread0Trampoline.performOnMainThread { calls += 1 }
      #expect(calls == 1)
    }

    @Test("A synchronous query from a worker returns nil without running the callback")
    func workerSkipsQuery() async {
      let result = await Task.detached {
        MacThread0Trampoline.runIfMainThread { true }
      }.value
      #expect(result == nil)
    }

    @Test("A worker wakes an idle main run loop in a non-default common mode")
    @MainActor
    func workerWakesCommonMode() {
      // A private mode isolates this nested run loop from other tests and needs no NSWindow.
      let mode = RunLoop.Mode(rawValue: "SerenaThread0CallbackTestMode")
      let cfMode = CFRunLoopMode(rawValue: mode.rawValue as CFString)
      let loop = CFRunLoopGetMain()
      CFRunLoopAddCommonMode(loop, cfMode)
      let keepAlive = Timer(timeInterval: 5, repeats: false) { _ in }
      RunLoop.main.add(keepAlive, forMode: mode)
      defer { keepAlive.invalidate() }

      // Submit only once the loop has drained pending blocks and is about to sleep.
      let observer = CFRunLoopObserverCreateWithHandler(
        nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 0
      ) { _, _ in
        Thread.detachNewThread {
          MacThread0Trampoline.performOnMainThread {
            guard Thread.isMainThread, RunLoop.current.currentMode == mode else { return }
            CFRunLoopStop(CFRunLoopGetMain())
          }
        }
      }
      CFRunLoopAddObserver(loop, observer, cfMode)
      defer { CFRunLoopObserverInvalidate(observer) }
      let result = CFRunLoopRunInMode(cfMode, 2, false)
      #expect(result == .stopped)
    }
  }
#endif
