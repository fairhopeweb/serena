import SwiftParser
import SwiftSyntax

/// Use physical lines (including both braces) in every conditional compilation branch.
final class BodyVisitor: SyntaxVisitor {
  private let locations: SourceLocationConverter
  private var bodies: [String: [Int]] = [:]
  private var annotations: [String: Int] = [:]

  static func inspect(_ source: String, path: String) throws -> [String: Int] {
    let tree = Parser.parse(source: source)
    guard !tree.hasError else { throw Failure("\(path): could not parse Swift source") }
    let visitor = BodyVisitor(locations: SourceLocationConverter(fileName: path, tree: tree))
    visitor.walk(tree)
    var exceptions = visitor.annotations
    for (key, sizes) in visitor.bodies {
      for (rank, lines) in sizes.sorted(by: >).enumerated() {
        exceptions[rank == 0 ? key : "\(key) #\(rank + 1)"] = lines
      }
    }
    return exceptions
  }

  private init(locations: SourceLocationConverter) {
    self.locations = locations
    super.init(viewMode: .sourceAccurate)
  }

  private func measure(_ body: some BracedSyntax, limit: Int) {
    let start = locations.location(for: body.leftBrace.positionAfterSkippingLeadingTrivia).line
    let end = locations.location(for: body.rightBrace.positionAfterSkippingLeadingTrivia).line
    let lines = end - start + 1
    if lines >= limit { bodies[declarationKey(body), default: []].append(lines) }
  }

  override func visit(_ node: MemberBlockSyntax) -> SyntaxVisitorContinueKind {
    measure(node, limit: 350)
    return .visitChildren
  }

  override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
    switch node.parent?.kind {
    case .functionDecl, .initializerDecl, .deinitializerDecl, .accessorDecl:
      measure(node, limit: 80)
    default:
      break
    }
    return .visitChildren
  }

  override func visit(_ node: AccessorBlockSyntax) -> SyntaxVisitorContinueKind {
    if case .getter = node.accessors { measure(node, limit: 80) }
    return .visitChildren
  }

  override func visit(_ node: AttributeSyntax) -> SyntaxVisitorContinueKind {
    let name = node.attributeName.trimmedDescription
    if name == "unchecked" || name == "preconcurrency" {
      annotations["@\(name)", default: 0] += 1
    }
    return .visitChildren
  }

  override func visit(_ node: DeclModifierSyntax) -> SyntaxVisitorContinueKind {
    if node.name.text == "nonisolated", node.detail?.detail.text == "unsafe" {
      annotations["nonisolated(unsafe)", default: 0] += 1
    }
    return .visitChildren
  }
}
