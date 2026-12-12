public import SerenaCore
private import Synchronization

/// JSON-RPC 2.0 request/response identifier.
public enum JSONRPCID: Sendable, Equatable, Hashable {
  case int(Int64)
  case string(String)
  case null

  package func toJSON() -> JSONValue {
    switch self {
    case .int(let value):
      return .int(value)
    case .string(let value):
      return .string(value)
    case .null:
      return .null
    }
  }

  package static func fromJSON(_ value: JSONValue) -> JSONRPCID? {
    switch value {
    case .int(let num):
      return .int(num)
    case .string(let str):
      return .string(str)
    case .null:
      return .null
    default:
      return nil
    }
  }
}

/// Standard JSON-RPC 2.0 error payload and `Error` type.
public struct JSONRPCError: Error, Sendable, Equatable, CustomStringConvertible {
  public static let parseError: Int64 = -32_700
  public static let invalidRequest: Int64 = -32_600
  public static let methodNotFound: Int64 = -32_601
  public static let invalidParams: Int64 = -32_602
  public static let internalError: Int64 = -32_603
  /// The inspected window or semantic revision cannot safely receive this action.
  public static let staleRevision: Int64 = -32_001
  /// The bridge lost the action reply and cannot safely repeat the request.
  public static let actionDeliveryUnknown: Int64 = -32_002

  public let code: Int64
  public let message: String
  public let data: JSONValue?

  public init(code: Int64, message: String, data: JSONValue? = nil) {
    self.code = code
    self.message = message
    self.data = data
  }

  public var description: String {
    "JSONRPCError(code: \(code), message: \(message))"
  }

  package static func makeParseError(_ message: String, data: JSONValue? = nil) -> Self {
    Self(code: Self.parseError, message: message, data: data)
  }

  package static func makeInvalidRequest(_ message: String, data: JSONValue? = nil) -> Self {
    Self(code: Self.invalidRequest, message: message, data: data)
  }

  package static func makeMethodNotFound(_ method: String) -> Self {
    Self(code: Self.methodNotFound, message: "Method not found: \(method)")
  }

  package static func makeInvalidParams(_ message: String, data: JSONValue? = nil) -> Self {
    Self(code: Self.invalidParams, message: message, data: data)
  }

  package static func makeInternalError(_ message: String, data: JSONValue? = nil) -> Self {
    Self(code: Self.internalError, message: message, data: data)
  }

  package func toJSON() -> JSONValue {
    var dict: [String: JSONValue] = [
      "code": .int(code),
      "message": .string(message),
    ]
    if let data {
      dict["data"] = data
    }
    return .object(dict)
  }

  package static func fromJSON(_ value: JSONValue) -> Self? {
    guard case .object(let dict) = value,
      let code = dict["code"]?.intValue,
      let message = dict["message"]?.stringValue
    else {
      return nil
    }
    return Self(code: code, message: message, data: dict["data"])
  }
}

/// Failure returned by `JSONRPCRequest.parse(_:)`, preserving parsed request `id` when available.
package struct JSONRPCRequestParseFailure: Error, Sendable, Equatable {
  package let error: JSONRPCError
  package let id: JSONRPCID

  package init(error: JSONRPCError, id: JSONRPCID) {
    self.error = error
    self.id = id
  }
}

/// JSON-RPC 2.0 request message.
package struct JSONRPCRequest: Sendable, Equatable {
  package let jsonrpc: String
  package let id: JSONRPCID?
  package let method: String
  package let params: JSONValue?

  package init(
    id: JSONRPCID? = nil,
    method: String,
    params: JSONValue? = nil,
    jsonrpc: String = "2.0"
  ) {
    self.jsonrpc = jsonrpc
    self.id = id
    self.method = method
    self.params = params
  }

  package func toJSON() -> JSONValue {
    var dict: [String: JSONValue] = [
      "jsonrpc": .string(jsonrpc),
      "method": .string(method),
    ]
    if let id {
      dict["id"] = id.toJSON()
    }
    if let params {
      dict["params"] = params
    }
    return .object(dict)
  }

  package func encode() -> String {
    toJSON().encode()
  }

  /// Parses and validates a JSON-RPC 2.0 request line, preserving `id` on invalid-request errors.
  package static func parse(
    _ text: String
  ) -> Result<JSONRPCRequest, JSONRPCRequestParseFailure> {
    let raw: JSONValue
    do {
      raw = try JSONValue.parse(text)
    } catch {
      return .failure(
        JSONRPCRequestParseFailure(error: .makeParseError("Malformed JSON: \(error)"), id: .null)
      )
    }
    guard case .object(let dict) = raw else {
      return .failure(
        JSONRPCRequestParseFailure(
          error: .makeInvalidRequest("Request must be a JSON object"),
          id: .null
        )
      )
    }

    var parsedID: JSONRPCID?
    if let rawID = dict["id"] {
      guard let validID = JSONRPCID.fromJSON(rawID) else {
        return .failure(
          JSONRPCRequestParseFailure(
            error: .makeInvalidRequest("Field 'id' must be string, integer, or null"),
            id: .null
          )
        )
      }
      parsedID = validID
    }
    let errorID = parsedID ?? .null

    guard dict["jsonrpc"]?.stringValue == "2.0" else {
      return .failure(
        JSONRPCRequestParseFailure(
          error: .makeInvalidRequest("Field 'jsonrpc' must be \"2.0\""),
          id: errorID
        )
      )
    }
    guard let method = dict["method"]?.stringValue, !method.isEmpty else {
      return .failure(
        JSONRPCRequestParseFailure(
          error: .makeInvalidRequest("Field 'method' must be a non-empty string"),
          id: errorID
        )
      )
    }
    if let params = dict["params"] {
      switch params {
      case .object, .array, .null:
        break
      default:
        let error = JSONRPCError.makeInvalidRequest("Field 'params' must be object, array, or null")
        return .failure(JSONRPCRequestParseFailure(error: error, id: errorID))
      }
    }
    return .success(JSONRPCRequest(id: parsedID, method: method, params: dict["params"]))
  }
}

/// JSON-RPC 2.0 response message.
package struct JSONRPCResponse: Sendable, Equatable {
  package let jsonrpc: String
  package let id: JSONRPCID
  package let result: JSONValue?
  package let error: JSONRPCError?

  private init(id: JSONRPCID, result: JSONValue?, error: JSONRPCError?) {
    self.jsonrpc = "2.0"
    self.id = id
    self.result = result
    self.error = error
  }

  package static func success(id: JSONRPCID, result: JSONValue) -> Self {
    Self(id: id, result: result, error: nil)
  }

  package static func failure(id: JSONRPCID, error: JSONRPCError) -> Self {
    Self(id: id, result: nil, error: error)
  }

  package func toJSON() -> JSONValue {
    var dict: [String: JSONValue] = [
      "jsonrpc": .string(jsonrpc),
      "id": id.toJSON(),
    ]
    if let error {
      dict["error"] = error.toJSON()
    } else {
      dict["result"] = result ?? .null
    }
    return .object(dict)
  }

  package func encode() -> String {
    toJSON().encode()
  }

  package static func parse(_ text: String) throws(JSONRPCError) -> JSONRPCResponse {
    let raw: JSONValue
    do {
      raw = try JSONValue.parse(text)
    } catch {
      throw .makeParseError("Malformed JSON-RPC response: \(error)")
    }
    guard case .object(let dict) = raw,
      dict["jsonrpc"]?.stringValue == "2.0",
      let rawID = dict["id"],
      let id = JSONRPCID.fromJSON(rawID)
    else {
      throw .makeInvalidRequest("Invalid JSON-RPC response envelope")
    }
    if dict["error"] != nil && dict["result"] != nil {
      throw .makeInvalidRequest("Response must not contain both 'result' and 'error'")
    }
    if let rawError = dict["error"] {
      guard let parsedError = JSONRPCError.fromJSON(rawError) else {
        throw .makeInvalidRequest("Invalid JSON-RPC error object")
      }
      return .failure(id: id, error: parsedError)
    }
    guard let resultValue = dict["result"] else {
      throw .makeInvalidRequest("Response missing both 'result' and 'error'")
    }
    return .success(id: id, result: resultValue)
  }
}

/// Typed live knob value exposed to the agent inspector.
public enum InspectorKnobValue: Sendable, Equatable {
  case float(Double)
  case bool(Bool)
  case string(String)

  package var typeName: String {
    switch self {
    case .float: return "float"
    case .bool: return "bool"
    case .string: return "string"
    }
  }

  package func toJSON() -> JSONValue {
    switch self {
    case .float(let value): return .double(value)
    case .bool(let value): return .bool(value)
    case .string(let value): return .string(value)
    }
  }
}

/// Metadata and current value for one live-tunable knob entry.
public struct InspectorKnobEntry: Sendable, Equatable {
  public let id: String
  public var value: InspectorKnobValue
  public let minValue: Double?
  public let maxValue: Double?
  public let description: String
  package let provenance: SourceProvenance?

  public init(
    id: String,
    value: InspectorKnobValue,
    minValue: Double? = nil,
    maxValue: Double? = nil,
    description: String = "",
    provenance: SourceProvenance? = nil
  ) {
    self.id = id
    self.value = value
    self.minValue = minValue?.isFinite == true ? minValue : nil
    self.maxValue = maxValue?.isFinite == true ? maxValue : nil
    self.description = description
    self.provenance = provenance
  }

  package func toJSON() -> JSONValue {
    var dict: [String: JSONValue] = [
      "id": .string(id),
      "type": .string(value.typeName),
      "value": value.toJSON(),
      "min": minValue.map { .double($0) } ?? .null,
      "max": maxValue.map { .double($0) } ?? .null,
      "description": .string(description),
    ]
    if let provenance {
      dict["provenance"] = .string(provenance.description)
    }
    return .object(dict)
  }
}

/// Thread-safe `Mutex`-backed live knob store with bounds validation and change notifications.
public final class InspectorKnobStore: Sendable {
  private struct State: Sendable {
    var entries: [String: InspectorKnobEntry] = [:]
    var onChange: (@Sendable (InspectorKnobEntry) -> Void)?
  }

  private let state: Mutex<State>

  public init(onChange: (@Sendable (InspectorKnobEntry) -> Void)? = nil) {
    self.state = Mutex(State(entries: [:], onChange: onChange))
  }

  public func setChangeHandler(_ handler: (@Sendable (InspectorKnobEntry) -> Void)?) {
    state.withLock { $0.onChange = handler }
  }

  public func register(_ entry: InspectorKnobEntry) {
    state.withLock { $0.entries[entry.id] = entry }
  }

  public func registerFloat(
    id: String,
    value: Double,
    min: Double? = nil,
    max: Double? = nil,
    description: String = "",
    provenance: SourceProvenance? = nil
  ) {
    register(
      InspectorKnobEntry(
        id: id,
        value: .float(value),
        minValue: min,
        maxValue: max,
        description: description,
        provenance: provenance
      )
    )
  }

  public func registerBool(
    id: String,
    value: Bool,
    description: String = "",
    provenance: SourceProvenance? = nil
  ) {
    register(
      InspectorKnobEntry(
        id: id,
        value: .bool(value),
        description: description,
        provenance: provenance
      )
    )
  }

  public func registerString(
    id: String,
    value: String,
    description: String = "",
    provenance: SourceProvenance? = nil
  ) {
    register(
      InspectorKnobEntry(
        id: id,
        value: .string(value),
        description: description,
        provenance: provenance
      )
    )
  }

  public func entry(for id: String) -> InspectorKnobEntry? {
    state.withLock { $0.entries[id] }
  }

  public func floatValue(for id: String) -> Double? {
    guard case .float(let value) = entry(for: id)?.value else { return nil }
    return value
  }

  public func boolValue(for id: String) -> Bool? {
    guard case .bool(let value) = entry(for: id)?.value else { return nil }
    return value
  }

  public func stringValue(for id: String) -> String? {
    guard case .string(let value) = entry(for: id)?.value else { return nil }
    return value
  }

  public func list() -> [InspectorKnobEntry] {
    state.withLock { current in
      current.entries.keys.sorted().compactMap { current.entries[$0] }
    }
  }

  @discardableResult
  public func set(
    id: String,
    value: InspectorKnobValue
  ) throws(JSONRPCError) -> InspectorKnobEntry {
    try set(id: id, jsonValue: value.toJSON())
  }

  @discardableResult
  package func set(id: String, jsonValue: JSONValue) throws(JSONRPCError) -> InspectorKnobEntry {
    typealias SetSuccess = (InspectorKnobEntry, (@Sendable (InspectorKnobEntry) -> Void)?)
    let outcome: Result<SetSuccess, JSONRPCError> = state.withLock { current in
      guard var entry = current.entries[id] else {
        return .failure(.makeInvalidParams("Unknown knob id: \(id)"))
      }
      switch Self.validatedValue(for: entry, incoming: jsonValue) {
      case .failure(let error):
        return .failure(error)
      case .success(let validated):
        entry.value = validated
        current.entries[id] = entry
        return .success((entry, current.onChange))
      }
    }
    switch outcome {
    case .failure(let error):
      throw error
    case .success(let pair):
      pair.1?(pair.0)
      return pair.0
    }
  }

  private static func validatedValue(
    for entry: InspectorKnobEntry,
    incoming: JSONValue
  ) -> Result<InspectorKnobValue, JSONRPCError> {
    switch entry.value {
    case .float:
      guard let number = incoming.doubleValue, number.isFinite else {
        return .failure(.makeInvalidParams("Knob '\(entry.id)' requires a finite number"))
      }
      if let minVal = entry.minValue, number < minVal {
        return .failure(.makeInvalidParams("Knob '\(entry.id)' value \(number) < min \(minVal)"))
      }
      if let maxVal = entry.maxValue, number > maxVal {
        return .failure(.makeInvalidParams("Knob '\(entry.id)' value \(number) > max \(maxVal)"))
      }
      return .success(.float(number))
    case .bool:
      guard let flag = incoming.boolValue else {
        return .failure(.makeInvalidParams("Knob '\(entry.id)' requires a boolean"))
      }
      return .success(.bool(flag))
    case .string:
      guard let text = incoming.stringValue else {
        return .failure(.makeInvalidParams("Knob '\(entry.id)' requires a string"))
      }
      return .success(.string(text))
    }
  }
}

/// Transport-agnostic JSON-RPC method handler decoupling `InspectorServer` from `Root: View`.
public protocol InspectorTarget: Sendable {
  func handle(method: String, params: JSONValue?) async throws -> JSONValue
}
