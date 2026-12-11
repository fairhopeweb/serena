import SwiftCompilerPlugin
import SwiftSyntaxMacros

@main
struct SerenaMacrosPlugin: CompilerPlugin {
  let providingMacros: [any Macro.Type] = [
    EntryMacro.self
  ]
}
