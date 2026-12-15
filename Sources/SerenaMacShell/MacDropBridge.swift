#if os(macOS)
  private import AppKit
  package import SerenaCore
  package import SerenaHostSPI
  private import SerenaMacWindow

  /// Thread-0 AppKit destination and drag source for one SDL window.
  @safe
  package final class MacDropBridge: NativeDropBridge {
    private let destination: Destination
    private let origin: MacDragOrigin

    private init(destination: Destination, origin: MacDragOrigin) {
      self.destination = destination
      self.origin = origin
    }

    package static func install(
      window: NativeSurfaceHandle,
      emit: @escaping @Sendable (HostEvent) -> Void
    ) -> MacDropBridge? {
      MacThread0Trampoline.runIfMainThread {
        guard let raw = unsafe window.rawPointer,
          let native = unsafe Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue()
            as? NSWindow,
          let content = native.contentView, let origin = MacDragOrigin(window: window)
        else { return nil }
        let destination = Destination(frame: content.bounds)
        destination.autoresizingMask = [.width, .height]
        destination.emit = emit
        destination.promises = MacPromisedDrop(emit: emit)
        destination.registerForDraggedTypes(
          Array(MacPasteboard.formats.values) + [.fileURL, .URL]
            + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }
        )
        content.addSubview(destination)
        return MacDropBridge(destination: destination, origin: origin)
      } ?? nil
    }

    package func beginDrag(_ payload: OSDragPayload) {
      MacThread0Trampoline.performOnMainThread { [origin] in
        var data = payload.payload
        if !payload.paths.isEmpty {
          let files = payload.paths.map { URL(fileURLWithPath: $0).absoluteString }
          data.setString(files.joined(separator: "\r\n"), for: .uriList)
        }
        let representations = MacPasteboard.items(data).map { item in
          Dictionary(
            uniqueKeysWithValues: item.types.compactMap { type in
              item.data(forType: type).map { (type.rawValue, Array($0)) }
            })
        }
        origin.begin(representations)
      }
    }

    package func close() {
      MacThread0Trampoline.performOnMainThread { [destination, origin] in
        destination.unregisterDraggedTypes()
        destination.promises?.close()
        destination.emit = nil
        destination.removeFromSuperview()
        origin.close()
      }
    }

    /// Classify a drag identically for hover and delivery. File URLs and promises may also
    /// advertise a thumbnail. That representation must not turn a promised movie into an image.
    internal struct Offer {
      let drop: FileDropEvent
      let kinds: Set<FileDropKind>
      let receivePromises: Bool

      var drag: FileDragEvent { .init(position: drop.position, kinds: kinds) }

      init(_ snapshot: ClipboardSnapshot, promisedTypes: [String], at point: SIMD2<Float>) {
        var payload = snapshot.payload
        let paths = (payload.uriList ?? []).compactMap { string -> String? in
          guard let url = URL(string: string), url.isFileURL else { return nil }
          return url.path
        }
        let promised = Set(promisedTypes.compactMap { MacPromisedDrop.kind(for: $0) })
        receivePromises = paths.isEmpty && !promised.isEmpty
        if receivePromises || !paths.isEmpty {
          payload.representations = payload.representations.filter {
            !$0.key.mimeString.hasPrefix("image/")
          }
        }
        drop = FileDropEvent(
          paths: paths, payload: payload, text: payload.plainText, position: point
        )
        var kinds = drop.kinds
        if receivePromises {
          kinds.insert(.file)
          kinds.formUnion(promised)
        } else if paths.isEmpty,
          snapshot.types.contains(where: { $0.mimeString.hasPrefix("image/") })
        {
          kinds.insert(.image)
        }
        self.kinds = kinds
      }
    }

    @MainActor
    private final class Destination: NSView {
      var emit: (@Sendable (HostEvent) -> Void)?
      var promises: MacPromisedDrop?

      override var isFlipped: Bool { true }
      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      private func position(_ sender: any NSDraggingInfo) -> SIMD2<Float> {
        let local = convert(sender.draggingLocation, from: nil)
        return SIMD2(Float(local.x), Float(local.y))
      }

      override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        promises?.cancel()
        return draggingUpdated(sender)
      }

      override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let board = sender.draggingPasteboard
        let offer = Offer(
          MacPasteboard.snapshot(board, includeData: false),
          promisedTypes: MacPromisedDrop.receivers(board).flatMap(\.fileTypes),
          at: position(sender)
        )
        guard !offer.kinds.isEmpty else {
          emit?(.fileDragLeave)
          return []
        }
        emit?(.fileDragHover(offer.drag))
        return .copy
      }

      override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        promises?.cancel()
        emit?(.fileDragLeave)
      }

      override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let board = sender.draggingPasteboard
        let receivers = MacPromisedDrop.receivers(board)
        let offer = Offer(
          MacPasteboard.snapshot(board, includeData: true),
          promisedTypes: receivers.flatMap(\.fileTypes), at: position(sender)
        )
        if offer.receivePromises {
          guard let promises else { return false }
          promises.receive(receivers, offer: offer)
          return true
        }
        let drop = offer.drop
        guard !drop.kinds.isEmpty else {
          emit?(.fileDragLeave)
          return false
        }
        emit?(.fileDrop(drop))
        return true
      }
    }
  }
#endif
