#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

/// Structured values crossing a JavaScript world boundary. No platform objects escape the driver.
public enum WebViewJSValue: Sendable, Hashable, Codable {
  case null
  case bool(Bool)
  case int(Int)
  case double(Double)
  case string(String)
  case array([WebViewJSValue])
  case object([String: WebViewJSValue])

  public init(from decoder: any Decoder) throws {
    let value = try decoder.singleValueContainer()
    if value.decodeNil() {
      self = .null
    } else if let item = try? value.decode(Bool.self) {
      self = .bool(item)
    } else if let item = try? value.decode(Int.self) {
      self = .int(item)
    } else if let item = try? value.decode(Double.self) {
      self = .double(item)
    } else if let item = try? value.decode(String.self) {
      self = .string(item)
    } else if let item = try? value.decode([Self].self) {
      self = .array(item)
    } else {
      self = .object(try value.decode([String: Self].self))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .null: try value.encodeNil()
    case .bool(let item): try value.encode(item)
    case .int(let item): try value.encode(item)
    case .double(let item): try value.encode(item)
    case .string(let item): try value.encode(item)
    case .array(let items): try value.encode(items)
    case .object(let items): try value.encode(items)
    }
  }
}

public enum WebViewContentWorld: Sendable, Hashable {
  case page
  case defaultClient
  case named(String)
}

public struct WebViewUserScript: Sendable, Hashable {
  public enum InjectionTime: Sendable, Hashable { case atDocumentStart, atDocumentEnd }
  public var source: String
  public var injectionTime: InjectionTime
  public var forMainFrameOnly: Bool
  public var world: WebViewContentWorld

  public init(
    source: String, injectionTime: InjectionTime = .atDocumentStart,
    forMainFrameOnly: Bool = true, world: WebViewContentWorld = .page
  ) {
    self.source = source
    self.injectionTime = injectionTime
    self.forMainFrameOnly = forMainFrameOnly
    self.world = world
  }
}

public struct WebViewFrameInfo: Sendable, Hashable {
  public let isMainFrame: Bool
  public let origin: String
  public let url: URL?

  public init(isMainFrame: Bool, origin: String, url: URL?) {
    self.isMainFrame = isMainFrame
    self.origin = origin
    self.url = url
  }
}

/// Check the sender’s frame and origin before granting access to a typed request.
public struct WebViewScriptRequest: Sendable, Hashable {
  public let name: String
  public let body: WebViewJSValue
  public let frameInfo: WebViewFrameInfo

  public init(name: String, body: WebViewJSValue, frameInfo: WebViewFrameInfo) {
    self.name = name
    self.body = body
    self.frameInfo = frameInfo
  }
}

public final class WebViewScriptMessageHandler: Sendable, Hashable {
  public let name: String
  public let world: WebViewContentWorld
  public let handler: @Sendable (WebViewScriptRequest) async throws -> WebViewJSValue

  public init(
    name: String, world: WebViewContentWorld = .defaultClient,
    handler: @escaping @Sendable (WebViewScriptRequest) async throws -> WebViewJSValue
  ) {
    self.name = name
    self.world = world
    self.handler = handler
  }

  public static func == (lhs: WebViewScriptMessageHandler, rhs: WebViewScriptMessageHandler) -> Bool
  {
    lhs === rhs
  }
  public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

public struct WebViewCapabilities: OptionSet, Sendable, Hashable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  public static let isolatedContentWorlds = Self(rawValue: 1 << 0)
  public static let contentRules = Self(rawValue: 1 << 1)
  public static let socks5Proxy = Self(rawValue: 1 << 2)
}

extension WebViewConfiguration {
  package func validate(for capabilities: WebViewCapabilities) throws(NativeSurfaceError) {
    if dataStore.socks5Proxy != nil && !capabilities.contains(.socks5Proxy) {
      throw .unavailable("SOCKS5 proxy configuration is unavailable")
    }
    if contentRuleList != nil && !capabilities.contains(.contentRules) {
      throw .ruleCompilationFailed
    }
    var names: [WebViewContentWorld: Set<String>] = [:]
    for name in scriptMessageNames {
      guard !name.isEmpty, names[.page, default: []].insert(name).inserted else {
        throw .creationFailed("Invalid or duplicate message name")
      }
    }
    for handler in scriptMessageHandlers {
      guard !handler.name.isEmpty,
        names[handler.world, default: []].insert(handler.name).inserted
      else { throw .creationFailed("Invalid or duplicate message handler") }
    }
    for world in userScripts.map(\.world) + Array(names.keys) {
      try world.validate(for: capabilities)
    }
  }
}

extension WebViewContentWorld {
  package func validate(for capabilities: WebViewCapabilities) throws(NativeSurfaceError) {
    if self == .named("") { throw .creationFailed("Empty content world name") }
    if self != .page && !capabilities.contains(.isolatedContentWorlds) {
      throw .unavailable("This engine cannot isolate content worlds")
    }
  }
}
