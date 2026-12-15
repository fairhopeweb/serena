#if os(macOS)
  internal import AppKit
  package import SerenaHostSPI
  private import SerenaMacWindow
  private import UniformTypeIdentifiers

  /// The window pump is the only caller. No AppKit object crosses the Thread-0 boundary.
  package struct MacClipboardDriver: NativeClipboardDriver {
    private let name: String?

    package init(name: String? = nil) { self.name = name }

    @MainActor
    private var board: NSPasteboard {
      if let name { return NSPasteboard(name: .init(name)) }
      return .general
    }

    package func snapshot(after revision: Int?, includeData: Bool) -> ClipboardSnapshot? {
      MacThread0Trampoline.runIfMainThread {
        let pasteboard = board
        guard includeData || pasteboard.changeCount != revision else { return nil }
        return MacPasteboard.snapshot(pasteboard, includeData: includeData)
      } ?? nil
    }

    package func write(_ payload: ClipboardPayload) -> Int? {
      MacThread0Trampoline.runIfMainThread {
        let pasteboard = board
        let items = MacPasteboard.items(payload)
        pasteboard.clearContents()
        guard items.isEmpty || pasteboard.writeObjects(items) else { return nil }
        return pasteboard.changeCount
      } ?? nil
    }

    /// Named boards used by platform harnesses must be released by the creating process.
    package func releaseNamedBoard() {
      guard name != nil else { return }
      _ = MacThread0Trampoline.runIfMainThread { board.releaseGlobally() }
    }
  }

  @MainActor
  internal enum MacPasteboard {
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let uriList = NSPasteboard.PasteboardType("org.serena.uri-list")
    private static let customPrefix = "org.serena.mime-"
    static let formats: [ClipboardMIME: NSPasteboard.PasteboardType] = [
      .plainText: .string, .html: .html, .rtf: .rtf, .rtfd: .rtfd, .png: .png, .tiff: .tiff,
      .jpeg: .init(UTType.jpeg.identifier), .gif: .init(UTType.gif.identifier),
      .heic: .init(UTType.heic.identifier), .webP: .init(UTType.webP.identifier), .uriList: uriList,
    ]

    static func items(_ payload: ClipboardPayload) -> [NSPasteboardItem] {
      guard !payload.isEmpty else { return [] }
      let first = NSPasteboardItem()
      var items = [first]
      for (mime, bytes) in payload.representations {
        let type =
          formats[mime] ?? .init(customPrefix + Data(mime.mimeString.utf8).base64EncodedString())
        first.setData(Data(bytes), forType: type)
      }
      if payload.isConcealed { first.setData(Data(), forType: concealed) }
      for (index, string) in (payload.uriList ?? []).enumerated() {
        let item = index == 0 ? first : NSPasteboardItem()
        let file = URL(string: string)?.isFileURL == true
        item.setString(string, forType: file ? .fileURL : .URL)
        if index != 0 { items.append(item) }
      }
      return items
    }

    static func snapshot(_ board: NSPasteboard, includeData: Bool) -> ClipboardSnapshot {
      let revision = board.changeCount
      let advertised = Set(board.types ?? [])
      var payload = ClipboardPayload(isConcealed: advertised.contains(concealed))
      var types: Set<ClipboardMIME> = []
      var remaining = 128 * 1024 * 1024
      for type in advertised {
        guard let mime = mime(for: type) else { continue }
        types.insert(mime)
        if mime == .plainText {
          if let value = board.string(forType: type) { payload.setString(value, for: .plainText) }
        } else if includeData, let data = board.data(forType: type), !data.isEmpty,
          data.count <= remaining
        {
          payload.set(Array(data), for: mime)
          remaining -= data.count
        }
      }
      if advertised.contains(.fileURL) || advertised.contains(.URL) {
        types.insert(.uriList)
        if payload.uriList == nil {
          let urls = (board.pasteboardItems ?? []).compactMap {
            $0.string(forType: .fileURL) ?? $0.string(forType: .URL)
          }
          if !urls.isEmpty { payload.setString(urls.joined(separator: "\r\n"), for: .uriList) }
        }
      }
      return .init(
        payload: payload, types: types.sorted { $0.mimeString < $1.mimeString },
        revision: revision)
    }

    private static func mime(for type: NSPasteboard.PasteboardType) -> ClipboardMIME? {
      if let known = formats.first(where: { $0.value == type }) { return known.key }
      guard type.rawValue.hasPrefix(customPrefix),
        let bytes = Data(base64Encoded: String(type.rawValue.dropFirst(customPrefix.count)))
      else { return nil }
      return .custom(String(decoding: bytes, as: UTF8.self))
    }
  }
#endif
