#if os(Linux) && canImport(Dispatch)
  private import Dispatch
  internal import SerenaHostSPI

  /// `DisplayReadSource` backed by `DispatchSourceRead` targeting `DispatchQueue.main`.
  /// Observes readiness only; never reads from or closes the borrowed file descriptor.
  final class LinuxDispatchReadSource: DisplayReadSource {
    private let source: any DispatchSourceRead

    var deliversOnMainLoop: Bool { true }

    init(fileDescriptor: Int32) {
      self.source = DispatchSource.makeReadSource(fileDescriptor: fileDescriptor, queue: .main)
    }

    func setEventHandler(_ handler: @escaping @Sendable () -> Void) {
      source.setEventHandler(handler: handler)
    }

    func setCancelHandler(_ handler: @escaping @Sendable () -> Void) {
      source.setCancelHandler(handler: handler)
    }

    func resume() {
      source.resume()
    }

    func suspend() {
      source.suspend()
    }

    func cancel() {
      source.cancel()
    }
  }

  /// Default Linux display read-source factory using `DispatchSource.makeReadSource`.
  struct LinuxDispatchReadSourceFactory: DisplayReadSourceFactory {
    func makeReadSource(
      fileDescriptor: Int32,
      backend: String
    ) throws(MainLoopError) -> sending any DisplayReadSource {
      guard fileDescriptor >= 0 else {
        throw MainLoopError.sourceRegistrationFailed(
          platform: "Linux",
          driver: backend,
          detail: "Invalid POSIX file descriptor \(fileDescriptor)"
        )
      }
      return LinuxDispatchReadSource(fileDescriptor: fileDescriptor)
    }
  }
#endif
