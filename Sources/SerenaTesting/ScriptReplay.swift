private import SerenaCore
public import SerenaHostSPI
public import SerenaUI

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

/// Typed errors thrown when parsing synthetic input replay scripts.
public enum ScriptReplayError: Error, Sendable, Equatable, CustomStringConvertible {
  case invalidJSON(String)
  case invalidRootFormat
  case invalidEventFormat(index: Int)
  case invalidTimestamp(index: Int)
  case invalidAction(index: Int, action: String?)
  case missingField(index: Int, field: String)
  case invalidField(index: Int, field: String, reason: String)

  public var description: String {
    switch self {
    case .invalidJSON(let message):
      return "Malformed script JSON: \(message)"
    case .invalidRootFormat:
      return "Script root must be a JSON array of event objects (or {\"events\": [...]})"
    case .invalidEventFormat(let index):
      return "Script entry \(index) must be a JSON object"
    case .invalidTimestamp(let index):
      return "Script entry \(index) has missing, negative, non-finite, or out-of-range 'at'"
    case .invalidAction(let index, let action):
      return "Script entry \(index) has unsupported action '\(action ?? "<missing>")'"
    case .missingField(let index, let field):
      return "Script entry \(index) is missing required field '\(field)'"
    case .invalidField(let index, let field, let reason):
      return "Script entry \(index) has invalid '\(field)': \(reason)"
    }
  }
}

/// Action carried by one timestamped `ScriptEvent`.
public enum ScriptAction: Sendable, Equatable {
  case click(
    x: Float,
    y: Float,
    button: PointerButton = .primary,
    clickCount: Int = 1,
    modifiers: KeyModifiers = []
  )
  case move(x: Float, y: Float, phase: PointerPhase = .moved, modifiers: KeyModifiers = [])
  case press(id: String)
  case focus(id: String)
  case type(text: String)
  case key(code: KeyCode, modifiers: KeyModifiers = [], text: String? = nil)
  case scroll(
    x: Float,
    y: Float,
    dx: Float = 0.0,
    dy: Float = 0.0,
    phase: ScrollInputPhase = .changed,
    modifiers: KeyModifiers = []
  )
  case resize(width: Float, height: Float)
  case theme(ColorScheme)
  case settle(maxFrames: Int = 240)
}

/// Single timestamped synthetic input event parsed from a `--script FILE.json` file.
public struct ScriptEvent: Sendable, Equatable {
  public let at: Double
  public let action: ScriptAction

  public init(at: Double, action: ScriptAction) {
    self.at = at
    self.action = action
  }
}

private enum ScriptJSON: Decodable, Sendable {
  case null
  case bool(Bool)
  case int(Int64)
  case double(Double)
  case string(String)
  case array([ScriptJSON])
  case object([String: ScriptJSON])

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Int64.self) {
      self = .int(value)
    } else if let value = try? container.decode(Double.self) {
      self = .double(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([ScriptJSON].self) {
      self = .array(value)
    } else if let value = try? container.decode([String: ScriptJSON].self) {
      self = .object(value)
    } else {
      throw DecodingError.dataCorruptedError(
        in: container,
        debugDescription: "Unsupported JSON value"
      )
    }
  }

  var isNull: Bool {
    if case .null = self { return true }
    return false
  }

  var stringValue: String? {
    if case .string(let v) = self { return v }
    return nil
  }

  var intValue: Int64? {
    if case .int(let v) = self { return v }
    return nil
  }

  var doubleValue: Double? {
    switch self {
    case .double(let v): return v
    case .int(let v): return Double(v)
    default: return nil
    }
  }

  var arrayValue: [ScriptJSON]? {
    if case .array(let v) = self { return v }
    return nil
  }
}

/// Synthetic input script parser and deterministic `VirtualClock` replayer backed by
/// `FoundationEssentials.JSONDecoder`.
public enum ScriptReplay {
  /// Maximum event timestamp accepted in a synthetic input script (24 hours in seconds).
  package static let maxTimestampSeconds: Double = 86_400.0

  /// Parses a JSON array (or `{"events": [...]}` object) into stably time-sorted `[ScriptEvent]`.
  public static func parse(_ json: String) throws(ScriptReplayError) -> [ScriptEvent] {
    let root: ScriptJSON
    do {
      root = try JSONDecoder().decode(ScriptJSON.self, from: Data(json.utf8))
    } catch {
      throw .invalidJSON(String(describing: error))
    }

    let items: [ScriptJSON]
    switch root {
    case .array(let array):
      items = array
    case .object(let dict):
      guard let array = dict["events"]?.arrayValue else {
        throw .invalidRootFormat
      }
      items = array
    default:
      throw .invalidRootFormat
    }

    var indexed: [(order: Int, event: ScriptEvent)] = []
    indexed.reserveCapacity(items.count)
    for (index, item) in items.enumerated() {
      let event = try Self.parseEvent(item, index: index)
      indexed.append((order: index, event: event))
    }

    indexed.sort { lhs, rhs in
      if lhs.event.at != rhs.event.at {
        return lhs.event.at < rhs.event.at
      }
      return lhs.order < rhs.order
    }
    return indexed.map(\.event)
  }

  /// Reads and parses a script JSON file at `path` using `POSIXFileIO`.
  public static func parseFile(at path: String) throws -> [ScriptEvent] {
    let text = try POSIXFileIO.readUTF8(at: path)
    return try Self.parse(text)
  }

  /// Replays `events` deterministically on `session`, advancing `VirtualClock` between timestamps.
  @UIActor
  public static func replay<Root: View>(
    _ events: [ScriptEvent],
    on session: HeadlessSession<Root>,
    fps: Double = 120.0,
    recordTrace: Bool = false
  ) async throws {
    for event in events {
      let current = session.clock.now.seconds
      if event.at > current + 1e-9 {
        let delta = Duration.seconds(event.at - current)
        _ = try await session.advance(by: delta, fps: fps, recordTrace: recordTrace)
      }
      try await Self.execute(event.action, on: session, fps: fps, recordTrace: recordTrace)
    }
  }
}

extension ScriptReplay {
  @UIActor
  private static func execute<Root: View>(
    _ action: ScriptAction,
    on session: HeadlessSession<Root>,
    fps: Double,
    recordTrace: Bool
  ) async throws {
    switch action {
    case .click(let x, let y, let button, let clickCount, let modifiers):
      try await session.click(
        at: SIMD2(x, y), button: button, clickCount: clickCount, modifiers: modifiers
      )
    case .move(let x, let y, let phase, let modifiers):
      let now = session.clock.now.seconds
      try await session.host.dispatch(
        .pointer(
          PointerEvent(position: SIMD2(x, y), phase: phase, modifiers: modifiers, timestamp: now)
        ),
        at: now
      )
      if session.host.needsCommit {
        _ = try await session.stepFrame(at: now, recordTrace: false)
      }
    case .press(let id):
      _ = try await session.press(id: id)
    case .focus(let id):
      _ = try await session.focus(id: id)
    case .type(let text):
      try await session.type(text)
    case .key(let code, let modifiers, let text):
      try await session.key(code, modifiers: modifiers, text: text)
    case .scroll(let x, let y, let dx, let dy, let phase, let modifiers):
      try await session.scroll(
        at: SIMD2(x, y), delta: SIMD2(dx, dy), phase: phase, modifiers: modifiers
      )
    case .resize(let width, let height):
      let now = session.clock.now.seconds
      try await session.host.dispatch(.resize(width: width, height: height), at: now)
      _ = try await session.stepFrame(at: now, recordTrace: false)
    case .theme(let scheme):
      try await session.setTheme(.preset(for: scheme))
    case .settle(let maxFrames):
      _ = try await session.settle(maxFrames: maxFrames, fps: fps, recordTrace: recordTrace)
    }
  }

  private static func parseEvent(
    _ value: ScriptJSON,
    index: Int
  ) throws(ScriptReplayError) -> ScriptEvent {
    guard case .object(let dict) = value else {
      throw .invalidEventFormat(index: index)
    }
    guard let at = dict["at"]?.doubleValue,
      at.isFinite && at >= 0.0 && at <= Self.maxTimestampSeconds
    else {
      throw .invalidTimestamp(index: index)
    }
    guard let actionName = dict["action"]?.stringValue else {
      throw .invalidAction(index: index, action: nil)
    }
    let modifiers = try Self.parseModifiers(dict["modifiers"], index: index)
    let action = try Self.parseAction(
      name: actionName.lowercased(),
      dict: dict,
      modifiers: modifiers,
      index: index
    )
    return ScriptEvent(at: at, action: action)
  }

  private static func parseAction(
    name: String,
    dict: [String: ScriptJSON],
    modifiers: KeyModifiers,
    index: Int
  ) throws(ScriptReplayError) -> ScriptAction {
    switch name {
    case "click":
      let x = try Self.requiredFloat(dict, key: "x", index: index)
      let y = try Self.requiredFloat(dict, key: "y", index: index)
      let buttonName = try Self.optionalString(dict, key: "button", index: index)
      let button = try Self.parsePointerButton(buttonName, index: index)
      let clickCount =
        try Self.optionalPositiveInt(dict, key: "clickCount", max: 16, index: index) ?? 1
      return .click(x: x, y: y, button: button, clickCount: clickCount, modifiers: modifiers)
    case "move":
      let x = try Self.requiredFloat(dict, key: "x", index: index)
      let y = try Self.requiredFloat(dict, key: "y", index: index)
      let phaseName = try Self.optionalString(dict, key: "phase", index: index)
      let phase = try Self.parsePointerPhase(phaseName, index: index)
      return .move(x: x, y: y, phase: phase, modifiers: modifiers)
    case "press":
      return .press(id: try Self.requiredIdentifier(dict, index: index))
    case "focus":
      return .focus(id: try Self.requiredIdentifier(dict, index: index))
    case "type":
      return .type(text: try Self.requiredString(dict, key: "text", index: index))
    case "key":
      let rawCode = try Self.requiredString(dict, key: "code", index: index)
      let code = try Self.parseKeyCode(rawCode, index: index)
      let text = try Self.optionalString(dict, key: "text", index: index)
      return .key(code: code, modifiers: modifiers, text: text)
    case "scroll":
      let x = try Self.requiredFloat(dict, key: "x", index: index)
      let y = try Self.requiredFloat(dict, key: "y", index: index)
      let dx = try Self.optionalFloat(dict, keys: ["dx", "deltaX"], index: index) ?? 0.0
      let dy = try Self.optionalFloat(dict, keys: ["dy", "deltaY"], index: index) ?? 0.0
      let phaseName = try Self.optionalString(dict, key: "phase", index: index)
      let phase = try Self.parseScrollPhase(phaseName, index: index)
      return .scroll(x: x, y: y, dx: dx, dy: dy, phase: phase, modifiers: modifiers)
    case "resize":
      let width = try Self.requiredFloat(dict, key: "width", index: index)
      let height = try Self.requiredFloat(dict, key: "height", index: index)
      guard width > 0 && height > 0 && width <= 16_384 && height <= 16_384 else {
        throw .invalidField(index: index, field: "width/height", reason: "must be in 1...16384")
      }
      return .resize(width: width, height: height)
    case "theme":
      let rawTheme = try Self.requiredString(dict, key: "theme", index: index)
      switch rawTheme.lowercased() {
      case "light": return .theme(.light)
      case "dark": return .theme(.dark)
      default:
        throw .invalidField(index: index, field: "theme", reason: "expected 'light' or 'dark'")
      }
    case "settle":
      let maxFrames =
        try Self.optionalPositiveInt(dict, key: "maxFrames", max: 100_000, index: index) ?? 240
      return .settle(maxFrames: maxFrames)
    default:
      throw .invalidAction(index: index, action: name)
    }
  }

  private static func requiredIdentifier(
    _ dict: [String: ScriptJSON],
    index: Int
  ) throws(ScriptReplayError) -> String {
    let presentKey = dict["id"] != nil ? "id" : (dict["key"] != nil ? "key" : "id")
    guard let raw = dict["id"] ?? dict["key"], !raw.isNull else {
      throw .missingField(index: index, field: "id")
    }
    guard let id = raw.stringValue, !id.isEmpty else {
      throw .invalidField(index: index, field: presentKey, reason: "must be a non-empty string")
    }
    return id
  }

  private static func requiredString(
    _ dict: [String: ScriptJSON],
    key: String,
    index: Int
  ) throws(ScriptReplayError) -> String {
    guard let raw = dict[key], !raw.isNull else {
      throw .missingField(index: index, field: key)
    }
    guard let text = raw.stringValue else {
      throw .invalidField(index: index, field: key, reason: "must be a string")
    }
    return text
  }

  private static func optionalString(
    _ dict: [String: ScriptJSON],
    key: String,
    index: Int
  ) throws(ScriptReplayError) -> String? {
    guard let raw = dict[key], !raw.isNull else { return nil }
    guard let text = raw.stringValue else {
      throw .invalidField(index: index, field: key, reason: "must be a string")
    }
    return text
  }

  private static func optionalPositiveInt(
    _ dict: [String: ScriptJSON],
    key: String,
    max limit: Int,
    index: Int
  ) throws(ScriptReplayError) -> Int? {
    guard let raw = dict[key], !raw.isNull else { return nil }
    guard let intVal = raw.intValue, intVal >= 1 && intVal <= Int64(limit) else {
      throw .invalidField(index: index, field: key, reason: "must be an integer in 1...\(limit)")
    }
    return Int(intVal)
  }

  private static func requiredFloat(
    _ dict: [String: ScriptJSON],
    key: String,
    index: Int
  ) throws(ScriptReplayError) -> Float {
    guard let raw = dict[key], !raw.isNull else {
      throw .missingField(index: index, field: key)
    }
    guard let value = raw.doubleValue, value.isFinite else {
      throw .invalidField(index: index, field: key, reason: "must be a finite number")
    }
    let narrowed = Float(value)
    guard narrowed.isFinite else {
      throw .invalidField(index: index, field: key, reason: "overflows finite Float range")
    }
    return narrowed
  }

  private static func optionalFloat(
    _ dict: [String: ScriptJSON],
    keys: [String],
    index: Int
  ) throws(ScriptReplayError) -> Float? {
    for key in keys {
      if let raw = dict[key], !raw.isNull {
        guard let value = raw.doubleValue, value.isFinite else {
          throw .invalidField(index: index, field: key, reason: "must be a finite number")
        }
        let narrowed = Float(value)
        guard narrowed.isFinite else {
          throw .invalidField(index: index, field: key, reason: "overflows finite Float range")
        }
        return narrowed
      }
    }
    return nil
  }

  private static func parseModifiers(
    _ value: ScriptJSON?,
    index: Int
  ) throws(ScriptReplayError) -> KeyModifiers {
    guard let value, !value.isNull else { return [] }
    guard let array = value.arrayValue else {
      throw .invalidField(index: index, field: "modifiers", reason: "must be an array of strings")
    }
    var result: KeyModifiers = []
    for item in array {
      guard let name = item.stringValue else {
        throw .invalidField(index: index, field: "modifiers", reason: "entries must be strings")
      }
      switch name.lowercased() {
      case "shift": result.insert(.shift)
      case "control", "ctrl": result.insert(.control)
      case "alt", "option": result.insert(.alt)
      case "meta", "cmd", "command", "super": result.insert(.meta)
      case "capslock": result.insert(.capsLock)
      default:
        throw .invalidField(index: index, field: "modifiers", reason: "unknown modifier '\(name)'")
      }
    }
    return result
  }

  private static func parsePointerButton(
    _ name: String?,
    index: Int
  ) throws(ScriptReplayError) -> PointerButton {
    guard let name else { return .primary }
    switch name.lowercased() {
    case "primary", "left": return .primary
    case "secondary", "right": return .secondary
    case "auxiliary", "middle": return .auxiliary
    case "back": return .back
    case "forward": return .forward
    default:
      throw .invalidField(index: index, field: "button", reason: "unknown button '\(name)'")
    }
  }

  private static func parsePointerPhase(
    _ name: String?,
    index: Int
  ) throws(ScriptReplayError) -> PointerPhase {
    guard let name else { return .moved }
    switch name.lowercased() {
    case "moved", "move": return .moved
    case "down": return .down
    case "up": return .up
    case "entered", "enter": return .entered
    case "exited", "exit": return .exited
    case "cancelled", "cancel": return .cancelled
    default:
      throw .invalidField(index: index, field: "phase", reason: "unknown pointer phase '\(name)'")
    }
  }

  private static func parseScrollPhase(
    _ name: String?,
    index: Int
  ) throws(ScriptReplayError) -> ScrollInputPhase {
    guard let name else { return .changed }
    switch name.lowercased() {
    case "maybegin", "may-begin": return .mayBegin
    case "began": return .began
    case "changed": return .changed
    case "ended": return .ended
    case "momentum": return .momentum
    case "cancelled": return .cancelled
    case "discrete": return .discrete
    default:
      throw .invalidField(index: index, field: "phase", reason: "unknown scroll phase '\(name)'")
    }
  }

  private static let keyCodeTable: [String: KeyCode] = [
    "a": .a, "b": .b, "c": .c, "d": .d, "e": .e, "f": .f, "g": .g, "h": .h,
    "i": .i, "j": .j, "k": .k, "l": .l, "m": .m, "n": .n, "o": .o, "p": .p,
    "q": .q, "r": .r, "s": .s, "t": .t, "u": .u, "v": .v, "w": .w, "x": .x,
    "y": .y, "z": .z,
    "0": .digit0, "digit0": .digit0, "1": .digit1, "digit1": .digit1,
    "2": .digit2, "digit2": .digit2, "3": .digit3, "digit3": .digit3,
    "4": .digit4, "digit4": .digit4, "5": .digit5, "digit5": .digit5,
    "6": .digit6, "digit6": .digit6, "7": .digit7, "digit7": .digit7,
    "8": .digit8, "digit8": .digit8, "9": .digit9, "digit9": .digit9,
    "enter": .enter, "return": .enter, "escape": .escape, "esc": .escape,
    "tab": .tab, "backspace": .backspace, "delete": .delete, "space": .space,
    "arrowup": .arrowUp, "up": .arrowUp, "arrowdown": .arrowDown, "down": .arrowDown,
    "arrowleft": .arrowLeft, "left": .arrowLeft, "arrowright": .arrowRight, "right": .arrowRight,
    "home": .home, "end": .end, "pageup": .pageUp, "pagedown": .pageDown,
    "f1": .f1, "f2": .f2, "f3": .f3, "f4": .f4, "f5": .f5, "f6": .f6,
    "f7": .f7, "f8": .f8, "f9": .f9, "f10": .f10, "f11": .f11, "f12": .f12,
  ]

  private static func parseKeyCode(
    _ name: String,
    index: Int
  ) throws(ScriptReplayError) -> KeyCode {
    guard let code = Self.keyCodeTable[name.lowercased()] else {
      throw .invalidField(index: index, field: "code", reason: "unknown key code '\(name)'")
    }
    return code
  }
}
