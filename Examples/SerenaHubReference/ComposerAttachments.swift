import Serena

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

/// Draft and sent rows offer the same clipboard representations and native file paths.
struct ComposerAttachment: Identifiable, Equatable {
  let id = UUID().uuidString
  let title: String
  let data: OSDragPayload

  static func file(_ path: String, concealed: Bool) -> Self {
    let name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last
    var payload = ClipboardPayload(isConcealed: concealed)
    payload.setString(URL(fileURLWithPath: path, isDirectory: false).absoluteString, for: .uriList)
    return Self(
      title: name.map(String.init) ?? "File", data: .init(paths: [path], payload: payload))
  }

  static func rich(_ payload: ClipboardPayload) -> Self? {
    let formats: [ClipboardMIME] = [
      .png, .jpeg, .gif, .webP, .heic, .tiff, .rtfd, .rtf,
    ]
    guard let format = formats.first(where: { payload.data(for: $0)?.isEmpty == false }) else {
      return nil
    }
    let type = format.mimeString.split(separator: "/").last?.uppercased() ?? "File"
    let label = format == .rtf || format == .rtfd ? "Rich text" : "Image"
    return Self(title: "\(label) · \(type)", data: .init(payload: payload))
  }
}

extension ReferenceEditor {
  func handlePaste(_ payload: ClipboardPayload) -> Bool {
    let files = (payload.uriList ?? []).compactMap { uri -> String? in
      guard let url = URL(string: uri), url.isFileURL, !url.path.isEmpty else { return nil }
      return url.path
    }
    if !files.isEmpty {
      attachments += files.map { .file($0, concealed: payload.isConcealed) }
    } else if let item = ComposerAttachment.rich(payload) {
      attachments.append(item)
    } else if let text = payload.plainText ?? payload.uriList?.joined(separator: "\n"),
      !text.isEmpty
    {
      let count = 1 + text.lazy.filter(\.isNewline).count
      if count >= 50 {
        attachments.append(.init(title: "Text · \(count) lines", data: .init(payload: payload)))
      } else {
        controller.apply(.paste(text))
      }
    } else {
      return false
    }
    return true
  }

  func drop(_ event: FileDropEvent) {
    // Native file promises resolve to local paths alongside any preview representations.
    if !event.paths.isEmpty {
      attachments += event.paths.map { .file($0, concealed: event.payload.isConcealed) }
    } else if !handlePaste(event.payload), let text = event.text {
      _ = handlePaste(.plainText(text))
    }
  }
}
