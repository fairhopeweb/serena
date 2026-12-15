/// Kinds accepted by an OS drag destination. The source may offer several alternatives.
public enum FileDropKind: Sendable, Hashable, CaseIterable {
  case file
  case text
  case image
  case video
  case url
}

public struct FileDragEvent: Sendable, Hashable {
  public let position: SIMD2<Float>
  public let kinds: Set<FileDropKind>
  /// Held by the destination while native providers are still producing files.
  package var cancellation: FileDropReceipt?

  public init(position: SIMD2<Float>, kinds: Set<FileDropKind> = [.file, .text]) {
    self.position = SIMD2(
      position.x.isFinite ? position.x : 0, position.y.isFinite ? position.y : 0)
    self.kinds = kinds
  }
}

extension FileDropEvent {
  public var kinds: Set<FileDropKind> {
    var result = Set<FileDropKind>()
    if !paths.isEmpty { result.insert(.file) }
    if text != nil { result.insert(.text) }
    if payload.uriList?.isEmpty == false { result.insert(.url) }
    if payload.availableTypes.contains(where: { $0.mimeString.hasPrefix("image/") }) {
      result.insert(.image)
    }
    for path in paths {
      switch path.split(separator: ".").last?.lowercased() {
      case "png", "jpeg", "jpg", "gif", "heic", "webp", "tif", "tiff": result.insert(.image)
      case "mp4", "mov": result.insert(.video)
      default: break
      }
    }
    return result
  }
}

/// Pasteboard representations to offer outside the app. File paths are absolute local paths.
public struct OSDragPayload: Sendable, Hashable {
  public var paths: [String]
  public var payload: ClipboardPayload

  public init(paths: [String] = [], payload: ClipboardPayload = .init()) {
    self.paths = paths
    self.payload = payload
  }

  public static func text(_ value: String) -> Self { .init(payload: .plainText(value)) }
  public static func files(_ paths: [String]) -> Self { .init(paths: paths) }
}

/// Attached by the desktop shell. No AppKit types escape the native window boundary.
package protocol NativeDropBridge: Sendable {
  func beginDrag(_ payload: OSDragPayload)
  func close()
}
