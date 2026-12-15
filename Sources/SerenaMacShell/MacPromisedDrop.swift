#if os(macOS)
  internal import AppKit
  internal import SerenaCore
  internal import SerenaHostSPI
  private import SerenaMacWindow
  private import UniformTypeIdentifiers

  /// A new drag, cancellation or window teardown fences late NSFileCoordinator callbacks.
  internal enum PromisedDropMachine: StateMachine {
    enum State: Sendable {
      case idle
      case receiving(Attempt, Int, FileDropEvent)
      case closed
    }

    enum Event: Sendable {
      case receive(count: Int, drop: FileDropEvent)
      case copied(Attempt, String?)
      case cancel
      case close
    }

    enum Effect: Sendable {
      case begin(Attempt)
      case discard(Attempt)
      case deliver(Attempt, FileDropEvent)
    }

    static func step(
      state: inout State, sequence: inout AttemptSequence, event: Event
    ) -> Effects<Effect> {
      if case .closed = state { return .none }
      var effects = Effects<Effect>.none
      switch event {
      case .copied(let id, let path):
        guard case .receiving(let token, let remaining, var drop) = state, id == token
        else { return .none }
        if let path { drop.paths.append(path) }
        if remaining > 1 {
          state = .receiving(token, remaining - 1, drop)
        } else {
          state = .idle
          effects.append(drop.paths.isEmpty ? .discard(id) : .deliver(id, drop))
        }
      case .receive, .cancel, .close:
        if case .receiving(let id, _, _) = state { effects.append(.discard(id)) }
        state = .idle
        if case .close = event { state = .closed }
        if case .receive(let count, let drop) = event, count > 0 {
          let token = sequence.next()
          state = .receiving(token, count, drop)
          effects.append(.begin(token))
        }
      }
      return effects
    }
  }

  @MainActor
  internal final class MacPromisedDrop {
    private var state = PromisedDropMachine.State.idle
    private var sequence = AttemptSequence()
    private var directories: [Attempt: URL] = [:]
    private let queue = OperationQueue()
    private let emit: @Sendable (HostEvent) -> Void

    init(emit: @escaping @Sendable (HostEvent) -> Void) {
      self.emit = emit
      queue.maxConcurrentOperationCount = 1
    }

    nonisolated static func kind(for identifier: String) -> FileDropKind? {
      guard let type = UTType(identifier) else { return nil }
      if type.conforms(to: .image) { return .image }
      if type.conforms(to: .mpeg4Movie) || type.conforms(to: .quickTimeMovie) { return .video }
      return nil
    }

    static func receivers(_ board: NSPasteboard) -> [NSFilePromiseReceiver] {
      let objects = board.readObjects(forClasses: [NSFilePromiseReceiver.self])
      return (objects as? [NSFilePromiseReceiver] ?? []).filter { receiver in
        receiver.fileTypes.contains { kind(for: $0) != nil }
      }
    }

    func receive(_ receivers: [NSFilePromiseReceiver], drop: FileDropEvent) {
      let count = receivers.reduce(0) { $0 + max(1, $1.fileTypes.count) }
      step(.receive(count: count, drop: drop), receivers: receivers)
    }

    func cancel() { step(.cancel) }

    func close() {
      step(.close)
      queue.cancelAllOperations()
      for url in directories.values { try? FileManager.default.removeItem(at: url) }
      directories.removeAll()
    }

    private func step(
      _ event: PromisedDropMachine.Event, receivers: [NSFilePromiseReceiver] = []
    ) {
      let effects = PromisedDropMachine.step(state: &state, sequence: &sequence, event: event)
      effects.forEachEffect { effect in
        switch effect {
        case .begin(let id):
          request(receivers, id: id)
        case .discard(let id):
          if let url = directories.removeValue(forKey: id) {
            try? FileManager.default.removeItem(at: url)
          }
          emit(.fileDragLeave)
        case .deliver(let id, let drop):
          if let root = directories[id] {
            try? FileManager.default.removeItem(at: root.appendingPathComponent("incoming"))
          }
          emit(.fileDrop(drop))
        }
      }
    }

    private func request(_ receivers: [NSFilePromiseReceiver], id: Attempt) {
      let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("serena-drop-\(UUID().uuidString)", isDirectory: true)
      let incoming = root.appendingPathComponent("incoming", isDirectory: true)
      directories[id] = root
      do {
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
      } catch {
        cancel()
        return
      }
      for receiver in receivers {
        receiver.receivePromisedFiles(atDestination: incoming, options: [:], operationQueue: queue)
        {
          @Sendable [weak self] url, error in
          // Copy synchronously while the provider's coordinated read is still valid.
          let path = error == nil ? Self.preserve(url, in: root) : nil
          MacThread0Trampoline.performOnMainThread { [weak self] in
            self?.step(.copied(id, path))
          }
        }
      }
    }

    nonisolated private static func preserve(_ url: URL, in root: URL) -> String? {
      guard url.isFileURL, let type = UTType(filenameExtension: url.pathExtension),
        kind(for: type.identifier) != nil,
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
        values.isRegularFile == true, values.isSymbolicLink != true
      else { return nil }
      let target = root.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
      do {
        try FileManager.default.copyItem(at: url, to: target)
        return target.path
      } catch {
        return nil
      }
    }
  }
#endif
