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
      case receive(count: Int, offer: MacDropBridge.Offer)
      case copied(Attempt, String?)
      case revoke(Attempt)
      case cancel
      case close
    }

    enum Effect: Sendable {
      case begin(Attempt, FileDragEvent)
      case discard(Attempt)
      case abort(Attempt)
      case deliver(Attempt, FileDropEvent)
    }

    static func step(
      state: inout State, sequence: inout AttemptSequence, event: Event
    ) -> Effects<Effect> {
      if case .closed = state { return .none }
      var effects = Effects<Effect>.none
      switch event {
      case .revoke(let id):
        guard case .receiving(let token, _, _) = state, id == token else { return .none }
        state = .idle
        return .one(.abort(id))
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
        if case .receive(let count, let offer) = event, count > 0 {
          let token = sequence.next()
          state = .receiving(token, count, offer.drop)
          effects.append(.begin(token, offer.drag))
        }
      }
      return effects
    }
  }

  @MainActor
  internal final class MacPromisedDrop {
    private var state = PromisedDropMachine.State.idle
    private var sequence = AttemptSequence()
    private(set) var directories: [Attempt: URL] = [:]
    private var queue: OperationQueue?
    private let emit: @Sendable (HostEvent) -> Void

    init(emit: @escaping @Sendable (HostEvent) -> Void) {
      self.emit = emit
    }

    isolated deinit { close() }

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

    func receive(_ receivers: [NSFilePromiseReceiver], offer: MacDropBridge.Offer) {
      let count = receivers.reduce(0) { $0 + max(1, $1.fileTypes.count) }
      step(.receive(count: count, offer: offer), receivers: receivers)
    }

    func cancel() { step(.cancel) }

    func close() {
      step(.close)
      for url in directories.values { try? FileManager.default.removeItem(at: url) }
      directories.removeAll()
    }

    func step(
      _ event: PromisedDropMachine.Event, receivers: [NSFilePromiseReceiver] = []
    ) {
      let effects = PromisedDropMachine.step(state: &state, sequence: &sequence, event: event)
      effects.forEachEffect { effect in
        switch effect {
        case .begin(let id, let drag):
          var offer = drag
          offer.cancellation = FileDropReceipt(attempt: id) { [weak self] in
            MacThread0Trampoline.performOnMainThread { [weak self] in
              self?.step(.revoke(id))
            }
          }
          emit(.fileDropBegan(id, offer))
          guard case .receiving(let token, _, _) = state, id == token else { return }
          request(receivers, id: id)
        case .discard(let id), .abort(let id):
          queue?.cancelAllOperations()
          queue = nil
          discardDirectory(for: id)
          // Host-initiated cancellation can run while the host is emptying its event queue.
          if case .discard = effect { emit(.fileDropResolved(id, nil)) }
        case .deliver(let id, let drop):
          queue = nil
          emit(.fileDropResolved(id, resolvedDrop(drop, for: id)))
        }
      }
    }

    private func discardDirectory(for id: Attempt) {
      guard let root = directories.removeValue(forKey: id) else { return }
      try? FileManager.default.removeItem(at: root)
    }

    func resolvedDrop(_ drop: FileDropEvent, for id: Attempt) -> FileDropEvent? {
      guard let root = directories[id] else { return nil }
      try? FileManager.default.removeItem(at: root.appendingPathComponent("incoming"))
      var result = drop
      result.receipt = FileDropReceipt(attempt: id) { [weak self] in
        MacThread0Trampoline.performOnMainThread { [weak self] in
          self?.discardDirectory(for: id)
        }
      }
      return result
    }

    func makeDirectory(for id: Attempt) throws -> URL {
      let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("serena-drop-\(UUID().uuidString)", isDirectory: true)
      let incoming = root.appendingPathComponent("incoming", isDirectory: true)
      directories[id] = root
      try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
      return root
    }

    private func request(_ receivers: [NSFilePromiseReceiver], id: Attempt) {
      let root: URL
      do {
        root = try makeDirectory(for: id)
      } catch {
        cancel()
        return
      }
      let incoming = root.appendingPathComponent("incoming", isDirectory: true)
      let queue = OperationQueue()
      queue.maxConcurrentOperationCount = 1
      self.queue = queue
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
