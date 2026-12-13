#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

/// Build Output API v3 expects regex routes, not project-level headers and rewrites.
struct Project: Decodable {
  struct Header: Decodable {
    let key: String
    let value: String
  }
  struct Rule: Decodable {
    let source: String
    let headers: [Header]
  }
  struct Rewrite: Decodable {
    let source: String
    let destination: String
  }
  let headers: [Rule]
  let rewrites: [Rewrite]

  struct Route: Encodable {
    var src: String?
    var dest: String?
    var handle: String?
    var headers: [String: String]?
    var `continue`: Bool?
  }
  struct Output: Encodable {
    let version = 3
    var routes: [Route] = []
  }

  func config() throws -> Data {
    func pattern(_ source: String) -> String {
      let path = source.replacing(".", with: "\\.").replacing("/:path*", with: "(?:/.*)?")
      return "^\(path)/?$"
    }
    var output = Output()
    for rule in headers {
      var fields: [String: String] = [:]
      for header in rule.headers { fields[header.key] = header.value }
      output.routes.append(Route(src: pattern(rule.source), headers: fields, continue: true))
    }
    output.routes.append(Route(handle: "filesystem"))
    for rule in rewrites {
      output.routes.append(Route(src: pattern(rule.source), dest: rule.destination))
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(output)
  }
}
