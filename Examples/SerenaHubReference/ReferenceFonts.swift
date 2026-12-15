import Serena

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

/// The workspace and its body text share the same registered families at every zoom level.
struct ReferenceFonts: Sendable {
  static let shared = load(relativeTo: CommandLine.arguments[0])

  let body: String
  let mono: String

  func font(_ size: Float, code: Bool = false, weight: Float = 450) -> Font {
    Font.custom(code ? mono : body, size: size)
      .features(["liga": 0, "calt": 0, "tnum": 1])
      .variation(.weight, weight)
  }

  static func load(relativeTo executable: String) -> Self {
    guard
      let assets = BundleLocator.locateBundle(
        named: "SerenaExamples_SerenaHubReference", relativeToExecutable: executable)
    else { return Self(body: "system", mono: "monospace") }
    func register(_ name: String) -> String? {
      guard
        let path = assets.findResource(
          named: name + "[wght].ttf", subdirectory: "Geist", preferHiDPI: false)
      else { return nil }
      let url = URL(fileURLWithPath: path)
      return try? FontRegistry.register(data: Data(contentsOf: url))
    }
    let body = register("Geist")
    _ = register("Geist-Italic")
    return Self(body: body ?? "system", mono: register("GeistMono") ?? "monospace")
  }
}
