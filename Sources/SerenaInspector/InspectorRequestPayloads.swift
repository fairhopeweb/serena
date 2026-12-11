#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

extension JSONValue {
  /// Validate in-process requests before the general-purpose JSON encoder can turn non-finite
  /// doubles into nulls, which Codable optional fields interpret as absent.
  internal func validateRequestParameters(depth: Int = 0) throws(JSONRPCError) {
    guard depth <= Self.defaultMaxDepth else {
      throw .makeInvalidParams("Request parameter nesting limit exceeded")
    }
    switch self {
    case .double(let number) where !number.isFinite:
      throw .makeInvalidParams("Request parameters must contain only finite numbers")
    case .array(let items):
      for item in items { try item.validateRequestParameters(depth: depth + 1) }
    case .object(let object):
      for value in object.values { try value.validateRequestParameters(depth: depth + 1) }
    default:
      break
    }
  }
}

/// `Codable` request parameter payloads for `AppHostInspectorAdapter` RPC methods.
internal enum InspectorRequestPayloads {
  internal struct TreeDump: Decodable, Sendable {
    let includeProvenance: Bool?
    let includeBounds: Bool?
  }

  internal struct Flush: Decodable, Sendable {
    let flush: Bool?
  }

  internal struct PickPixel: Decodable, Sendable {
    let x: Double
    let y: Double

    func validatedPoint() throws -> SIMD2<Float> {
      let fx = try validateNonNegativeFiniteFloat(x, key: "x")
      let fy = try validateNonNegativeFiniteFloat(y, key: "y")
      return SIMD2(fx, fy)
    }

    private func validateNonNegativeFiniteFloat(_ value: Double, key: String) throws -> Float {
      guard value.isFinite else {
        throw JSONRPCError.makeInvalidParams("Parameter '\(key)' must be a finite number")
      }
      let converted = Float(value)
      guard converted.isFinite else {
        throw JSONRPCError.makeInvalidParams("Parameter '\(key)' overflows Float range")
      }
      guard converted >= 0 else {
        throw JSONRPCError.makeInvalidParams("Parameter '\(key)' must be non-negative")
      }
      return converted
    }
  }

  internal struct A11yAudit: Decodable, Sendable {
    let minTargetSize: Double?

    func validatedMinTarget() throws -> Float {
      guard let val = minTargetSize else {
        return InspectorVisualAuditCodec.minHitTargetPoints
      }
      guard val.isFinite && val > 0.0 && val <= 1_024.0 else {
        throw JSONRPCError.makeInvalidParams("Parameter 'minTargetSize' must be in (0, 1024]")
      }
      return Float(val)
    }
  }

  internal struct PixelDiff: Decodable, Sendable {
    let channelTolerance: Int64?
    let includeDiffPng: Bool?
    let flush: Bool?

    func validatedTolerance() throws -> UInt8 {
      guard let value = channelTolerance else { return 0 }
      guard value >= 0 && value <= 255 else {
        throw JSONRPCError.makeInvalidParams(
          "Parameter 'channelTolerance' must be an int in 0...255"
        )
      }
      return UInt8(value)
    }
  }

  internal struct CaptureStrip: Decodable, Sendable {
    let frameCount: Int64?
    let stepSeconds: Double?

    func validated() throws -> (frameCount: Int, stepSeconds: Double) {
      let count = frameCount.map { Int(min(max($0, Int64(1)), Int64(12))) } ?? 4
      let step = stepSeconds ?? 0.05
      guard step.isFinite && step >= 0.0 && step <= 3_600.0 else {
        throw JSONRPCError.makeInvalidParams(
          "Parameter 'stepSeconds' must be a finite number in 0...3600"
        )
      }
      return (count, step)
    }
  }

  internal struct PerfMetrics: Decodable, Sendable {
    let reset: Bool?
    let recentLimit: Int64?

    func validatedRecentLimit() -> Int? {
      recentLimit.map { Int(min(max($0, Int64(0)), Int64(InspectorPerfCodec.maxRecentLimit))) }
    }
  }

  internal struct WindowResize: Decodable, Sendable {
    let width: Double
    let height: Double

    func validatedDimensions() throws -> (width: Int, height: Int) {
      let w = try clampDimension(width, key: "width")
      let h = try clampDimension(height, key: "height")
      return (w, h)
    }

    private func clampDimension(_ value: Double, key: String) throws -> Int {
      guard value.isFinite else {
        throw JSONRPCError.makeInvalidParams("Parameter '\(key)' must be a finite number")
      }
      return Int(min(max(value, 64.0), 8_192.0).rounded())
    }
  }

  internal struct SceneSwitch: Decodable, Sendable {
    let id: String?
    let scene: String?
    let name: String?

    func validatedSceneID() throws -> String {
      guard let sceneID = id ?? scene ?? name, !sceneID.isEmpty else {
        throw JSONRPCError.makeInvalidParams("Parameter 'id' must be a non-empty string")
      }
      return sceneID
    }
  }

  internal static func decode<T: Decodable>(_ type: T.Type, from args: [String: JSONValue]) throws
    -> T
  {
    let parameters = JSONValue.object(args)
    try parameters.validateRequestParameters()
    do {
      let data = try JSONEncoder().encode(parameters)
      return try JSONDecoder().decode(type, from: data)
    } catch {
      throw JSONRPCError.makeInvalidParams("Invalid RPC parameters: \(error)")
    }
  }
}
