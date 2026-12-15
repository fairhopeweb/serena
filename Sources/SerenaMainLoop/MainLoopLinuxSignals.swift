#if os(Linux) && canImport(Dispatch)
  private import CSerenaMainLoopSignals
  private import Dispatch
  internal import SerenaHostSPI

  /// Wakes an indefinite desktop wait on SIGINT or SIGTERM. Installation precedes SDL_Init so
  /// SDL leaves these dispositions alone. Only the initial thread touches the Swift callback.
  final class MainLoopLinuxSignals {
    private let source: any DispatchSourceRead
    private let owner: SerenaTerminationSignals

    init(onTerminationSignal: @escaping @Sendable () -> Void) throws(MainLoopError) {
      let owner = serena_termination_signals_start()
      guard owner.descriptor >= 0 else {
        throw .modeUnavailable(
          platform: "Linux",
          detail: "Cannot install the termination signal wake (errno \(-owner.descriptor))",
          remedy: "Check available file descriptors and process signal permissions"
        )
      }
      self.owner = owner
      source = DispatchSource.makeReadSource(fileDescriptor: owner.descriptor, queue: .main)
      source.setEventHandler {
        if serena_termination_signals_consume(owner) {
          onTerminationSignal()
        }
      }
      source.resume()
    }

    func shutdown() {
      serena_termination_signals_stop(owner)
      source.cancel()
    }

    deinit {
      shutdown()
    }
  }
#endif
