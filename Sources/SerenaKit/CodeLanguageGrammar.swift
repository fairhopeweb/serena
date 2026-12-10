/// Single-line comment syntax supported by table-driven `LanguageGrammar` definitions.
internal enum LineCommentStyle: UInt8, Sendable {
  case none = 0
  case doubleSlash = 1
  case hash = 2
  case doubleDash = 3
  case semicolon = 4
  case percent = 5
  case hashOrSemicolon = 6
  case doubleSlashOrHash = 7
}

/// Multiline block-comment delimiter syntax supported by `LanguageGrammar`.
internal enum BlockCommentStyle: UInt8, Sendable {
  case none = 0
  case cStyle = 1
  case nestedCStyle = 2
  case haskell = 3
  case ocaml = 4
  case lua = 5
  case html = 6
  case powershell = 7
  case julia = 8
}

/// Supported string literal syntax flags for a `LanguageGrammar`.
internal struct StringStyleFlags: OptionSet, Sendable {
  let rawValue: UInt16
  static let doubleQuote = Self(rawValue: 1 << 0)
  static let singleQuote = Self(rawValue: 1 << 1)
  static let backtick = Self(rawValue: 1 << 2)
  static let tripleDouble = Self(rawValue: 1 << 3)
  static let tripleSingle = Self(rawValue: 1 << 4)
  static let rustRaw = Self(rawValue: 1 << 5)
  static let nixIndented = Self(rawValue: 1 << 6)
  static let noEscapeSingle = Self(rawValue: 1 << 7)
  static let luaLongBracket = Self(rawValue: 1 << 8)
  static let multilineBacktick = Self(rawValue: 1 << 9)
}

/// Supported attribute/directive/variable prefix flags for a `LanguageGrammar`.
internal struct AttributeStyleFlags: OptionSet, Sendable {
  let rawValue: UInt16
  static let atIdent = Self(rawValue: 1 << 0)
  static let rustAttr = Self(rawValue: 1 << 1)
  static let rustLifetime = Self(rawValue: 1 << 2)
  static let dollarVar = Self(rawValue: 1 << 3)
  static let hashDirective = Self(rawValue: 1 << 4)
  static let colonAtom = Self(rawValue: 1 << 5)
  static let cSharpAttr = Self(rawValue: 1 << 6)
}

/// Special top-level line scanning modes for non-C-family grammars.
internal enum SpecialLexerMode: UInt8, Sendable {
  case standard = 0
  case markdown = 1
  case markup = 2
  case diff = 3
  case csv = 4
  case regex = 5
  case css = 6
  case yaml = 7
  case toml = 8
  case ini = 9
  case makefile = 10
  case dockerfile = 11
}

/// Table-driven lexical grammar specification for a `CodeLanguage`.
internal struct LanguageGrammar: Sendable {
  let lineComment: LineCommentStyle
  let blockComment: BlockCommentStyle
  let strings: StringStyleFlags
  let attributes: AttributeStyleFlags
  let specialMode: SpecialLexerMode
  let caseInsensitiveKeywords: Bool
  let pascalCaseIsType: Bool
  let keywords: Set<String>
  let builtinTypes: Set<String>

  init(
    lineComment: LineCommentStyle = .none,
    blockComment: BlockCommentStyle = .none,
    strings: StringStyleFlags = [.doubleQuote],
    attributes: AttributeStyleFlags = [],
    specialMode: SpecialLexerMode = .standard,
    caseInsensitiveKeywords: Bool = false,
    pascalCaseIsType: Bool = true,
    keywords: Set<String> = [],
    builtinTypes: Set<String> = []
  ) {
    self.lineComment = lineComment
    self.blockComment = blockComment
    self.strings = strings
    self.attributes = attributes
    self.specialMode = specialMode
    self.caseInsensitiveKeywords = caseInsensitiveKeywords
    self.pascalCaseIsType = pascalCaseIsType
    self.keywords = keywords
    self.builtinTypes = builtinTypes
  }
}

/// Registry mapping every `CodeLanguage` case to its `LanguageGrammar`.
internal enum CodeLanguageGrammar {
  static func grammar(for language: CodeLanguage) -> LanguageGrammar {
    if let g = systemsGrammar(for: language) { return g }
    if let g = jvmAndAppGrammar(for: language) { return g }
    if let g = functionalAndScriptGrammar(for: language) { return g }
    if let g = webAndConfigGrammar(for: language) { return g }
    return shellAndShaderGrammar(for: language)
  }

  private static func systemsGrammar(for language: CodeLanguage) -> LanguageGrammar? {
    switch language {
    case .swift:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .nestedCStyle,
        strings: [.doubleQuote, .tripleDouble], attributes: [.atIdent, .hashDirective],
        keywords: CodeGrammarTables.swiftKeywords, builtinTypes: CodeGrammarTables.swiftTypes
      )
    case .rust:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .nestedCStyle,
        strings: [.doubleQuote, .singleQuote, .rustRaw],
        attributes: [.rustAttr, .rustLifetime],
        keywords: CodeGrammarTables.rustKeywords, builtinTypes: CodeGrammarTables.rustTypes
      )
    case .go:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle,
        strings: [.doubleQuote, .singleQuote, .backtick, .multilineBacktick],
        keywords: CodeGrammarTables.goKeywords, builtinTypes: CodeGrammarTables.goTypes
      )
    case .c:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle,
        strings: [.doubleQuote, .singleQuote], attributes: [.hashDirective],
        keywords: CodeGrammarTables.cKeywords, builtinTypes: CodeGrammarTables.cTypes
      )
    case .cpp:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle,
        strings: [.doubleQuote, .singleQuote], attributes: [.hashDirective],
        keywords: CodeGrammarTables.cppKeywords, builtinTypes: CodeGrammarTables.cTypes
      )
    case .objc:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle,
        strings: [.doubleQuote, .singleQuote], attributes: [.atIdent, .hashDirective],
        keywords: CodeGrammarTables.objcKeywords, builtinTypes: CodeGrammarTables.cTypes
      )
    case .zig:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .none,
        strings: [.doubleQuote, .singleQuote], attributes: [.atIdent],
        keywords: CodeGrammarTables.zigKeywords, builtinTypes: CodeGrammarTables.zigTypes
      )
    default: return nil
    }
  }

  private static func jvmAndAppGrammar(for language: CodeLanguage) -> LanguageGrammar? {
    switch language {
    case .typescript, .tsx:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle,
        strings: [.doubleQuote, .singleQuote, .backtick, .multilineBacktick],
        attributes: [.atIdent],
        keywords: CodeGrammarTables.tsKeywords, builtinTypes: CodeGrammarTables.tsTypes
      )
    case .javascript, .jsx:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle,
        strings: [.doubleQuote, .singleQuote, .backtick, .multilineBacktick],
        attributes: [.atIdent], keywords: CodeGrammarTables.jsKeywords
      )
    case .python:
      return LanguageGrammar(
        lineComment: .hash,
        strings: [.doubleQuote, .singleQuote, .tripleDouble, .tripleSingle],
        attributes: [.atIdent],
        keywords: CodeGrammarTables.pythonKeywords, builtinTypes: CodeGrammarTables.pythonTypes
      )
    case .csharp:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle,
        strings: [.doubleQuote, .singleQuote, .tripleDouble],
        attributes: [.hashDirective, .cSharpAttr],
        keywords: CodeGrammarTables.csharpKeywords, builtinTypes: CodeGrammarTables.csharpTypes
      )
    case .java:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle,
        strings: [.doubleQuote, .singleQuote, .tripleDouble], attributes: [.atIdent],
        keywords: CodeGrammarTables.javaKeywords, builtinTypes: CodeGrammarTables.javaTypes
      )
    case .kotlin:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .nestedCStyle,
        strings: [.doubleQuote, .singleQuote, .tripleDouble], attributes: [.atIdent],
        keywords: CodeGrammarTables.kotlinKeywords, builtinTypes: CodeGrammarTables.kotlinTypes
      )
    case .scala:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .nestedCStyle,
        strings: [.doubleQuote, .singleQuote, .tripleDouble], attributes: [.atIdent],
        keywords: CodeGrammarTables.scalaKeywords, builtinTypes: CodeGrammarTables.kotlinTypes
      )
    case .dart:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .nestedCStyle,
        strings: [.doubleQuote, .singleQuote, .tripleDouble, .tripleSingle],
        attributes: [.atIdent],
        keywords: CodeGrammarTables.dartKeywords, builtinTypes: CodeGrammarTables.dartTypes
      )
    default: return nil
    }
  }

  private static func functionalAndScriptGrammar(for language: CodeLanguage) -> LanguageGrammar? {
    switch language {
    case .ruby:
      return LanguageGrammar(
        lineComment: .hash, strings: [.doubleQuote, .singleQuote],
        attributes: [.atIdent, .colonAtom], keywords: CodeGrammarTables.rubyKeywords
      )
    case .php:
      return LanguageGrammar(
        lineComment: .doubleSlashOrHash, blockComment: .cStyle,
        strings: [.doubleQuote, .singleQuote], attributes: [.dollarVar],
        keywords: CodeGrammarTables.phpKeywords, builtinTypes: CodeGrammarTables.phpTypes
      )
    case .lua:
      return LanguageGrammar(
        lineComment: .doubleDash, blockComment: .lua,
        strings: [.doubleQuote, .singleQuote, .luaLongBracket],
        pascalCaseIsType: false, keywords: CodeGrammarTables.luaKeywords
      )
    case .elixir:
      return LanguageGrammar(
        lineComment: .hash,
        strings: [.doubleQuote, .singleQuote, .tripleDouble, .tripleSingle],
        attributes: [.atIdent, .colonAtom], keywords: CodeGrammarTables.elixirKeywords
      )
    case .erlang:
      return LanguageGrammar(
        lineComment: .percent, strings: [.doubleQuote, .singleQuote],
        attributes: [.hashDirective], pascalCaseIsType: false,
        keywords: CodeGrammarTables.erlangKeywords
      )
    case .haskell:
      return LanguageGrammar(
        lineComment: .doubleDash, blockComment: .haskell,
        strings: [.doubleQuote, .singleQuote],
        keywords: CodeGrammarTables.haskellKeywords, builtinTypes: CodeGrammarTables.haskellTypes
      )
    case .ocaml:
      return LanguageGrammar(
        blockComment: .ocaml, strings: [.doubleQuote, .singleQuote],
        keywords: CodeGrammarTables.ocamlKeywords, builtinTypes: CodeGrammarTables.ocamlTypes
      )
    case .fsharp:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .ocaml,
        strings: [.doubleQuote, .singleQuote, .tripleDouble],
        keywords: CodeGrammarTables.fsharpKeywords, builtinTypes: CodeGrammarTables.ocamlTypes
      )
    case .clojure:
      return LanguageGrammar(
        lineComment: .semicolon, strings: [.doubleQuote], attributes: [.colonAtom],
        pascalCaseIsType: false, keywords: CodeGrammarTables.clojureKeywords
      )
    case .julia:
      return LanguageGrammar(
        lineComment: .hash, blockComment: .julia,
        strings: [.doubleQuote, .tripleDouble, .singleQuote], attributes: [.atIdent],
        keywords: CodeGrammarTables.juliaKeywords, builtinTypes: CodeGrammarTables.juliaTypes
      )
    case .r:
      return LanguageGrammar(
        lineComment: .hash, strings: [.doubleQuote, .singleQuote],
        pascalCaseIsType: false, keywords: CodeGrammarTables.rKeywords
      )
    default: return nil
    }
  }

  private static func webAndConfigGrammar(for language: CodeLanguage) -> LanguageGrammar? {
    switch language {
    case .sql:
      return LanguageGrammar(
        lineComment: .doubleDash, blockComment: .cStyle,
        strings: [.singleQuote, .doubleQuote], caseInsensitiveKeywords: true,
        pascalCaseIsType: false, keywords: CodeGrammarTables.sqlKeywords,
        builtinTypes: CodeGrammarTables.sqlTypes
      )
    case .graphql:
      return LanguageGrammar(
        lineComment: .hash, strings: [.doubleQuote, .tripleDouble], attributes: [.atIdent],
        keywords: CodeGrammarTables.graphqlKeywords, builtinTypes: CodeGrammarTables.graphqlTypes
      )
    case .html, .xml:
      return LanguageGrammar(
        blockComment: .html, strings: [.doubleQuote, .singleQuote],
        specialMode: .markup, pascalCaseIsType: false
      )
    case .css:
      return LanguageGrammar(
        blockComment: .cStyle, strings: [.doubleQuote, .singleQuote],
        specialMode: .css, pascalCaseIsType: false, keywords: CodeGrammarTables.cssKeywords
      )
    case .scss:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle,
        strings: [.doubleQuote, .singleQuote], attributes: [.dollarVar],
        specialMode: .css, pascalCaseIsType: false, keywords: CodeGrammarTables.cssKeywords
      )
    case .json:
      return LanguageGrammar(
        strings: [.doubleQuote], pascalCaseIsType: false, keywords: ["true", "false", "null"]
      )
    case .jsonc:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle, strings: [.doubleQuote],
        pascalCaseIsType: false, keywords: ["true", "false", "null"]
      )
    case .yaml:
      return LanguageGrammar(
        lineComment: .hash, strings: [.doubleQuote, .singleQuote], specialMode: .yaml,
        pascalCaseIsType: false, keywords: ["true", "false", "null", "yes", "no"]
      )
    case .toml:
      return LanguageGrammar(
        lineComment: .hash, strings: [.doubleQuote, .singleQuote, .tripleDouble, .tripleSingle],
        specialMode: .toml, pascalCaseIsType: false, keywords: ["true", "false"]
      )
    case .ini:
      return LanguageGrammar(
        lineComment: .hashOrSemicolon, strings: [.doubleQuote, .singleQuote],
        specialMode: .ini, pascalCaseIsType: false, keywords: ["true", "false", "yes", "no"]
      )
    case .markdown:
      return LanguageGrammar(specialMode: .markdown, pascalCaseIsType: false)
    default: return nil
    }
  }

  private static func shellAndShaderGrammar(for language: CodeLanguage) -> LanguageGrammar {
    switch language {
    case .shell:
      return LanguageGrammar(
        lineComment: .hash, strings: [.doubleQuote, .singleQuote, .noEscapeSingle, .backtick],
        attributes: [.dollarVar], pascalCaseIsType: false,
        keywords: CodeGrammarTables.shellKeywords
      )
    case .fish:
      return LanguageGrammar(
        lineComment: .hash, strings: [.doubleQuote, .singleQuote],
        attributes: [.dollarVar], pascalCaseIsType: false,
        keywords: CodeGrammarTables.fishKeywords
      )
    case .powershell:
      return LanguageGrammar(
        lineComment: .hash, blockComment: .powershell, strings: [.doubleQuote, .singleQuote],
        attributes: [.dollarVar], caseInsensitiveKeywords: true, pascalCaseIsType: false,
        keywords: CodeGrammarTables.powershellKeywords
      )
    case .dockerfile:
      return LanguageGrammar(
        lineComment: .hash, strings: [.doubleQuote, .singleQuote], attributes: [.dollarVar],
        specialMode: .dockerfile, caseInsensitiveKeywords: true, pascalCaseIsType: false,
        keywords: CodeGrammarTables.dockerfileKeywords
      )
    case .makefile:
      return LanguageGrammar(
        lineComment: .hash, strings: [.doubleQuote, .singleQuote], attributes: [.dollarVar],
        specialMode: .makefile, pascalCaseIsType: false,
        keywords: CodeGrammarTables.makefileKeywords
      )
    case .cmake:
      return LanguageGrammar(
        lineComment: .hash, strings: [.doubleQuote], attributes: [.dollarVar],
        caseInsensitiveKeywords: true, pascalCaseIsType: false,
        keywords: CodeGrammarTables.cmakeKeywords
      )
    case .nix:
      return LanguageGrammar(
        lineComment: .hash, blockComment: .cStyle, strings: [.doubleQuote, .nixIndented],
        pascalCaseIsType: false, keywords: CodeGrammarTables.nixKeywords
      )
    case .hcl:
      return LanguageGrammar(
        lineComment: .doubleSlashOrHash, blockComment: .cStyle, strings: [.doubleQuote],
        pascalCaseIsType: false, keywords: CodeGrammarTables.hclKeywords
      )
    case .protobuf:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle, strings: [.doubleQuote, .singleQuote],
        keywords: CodeGrammarTables.protoKeywords, builtinTypes: CodeGrammarTables.protoTypes
      )
    case .wgsl:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .nestedCStyle, attributes: [.atIdent],
        keywords: CodeGrammarTables.wgslKeywords, builtinTypes: CodeGrammarTables.wgslTypes
      )
    case .msl:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle, strings: [.doubleQuote],
        attributes: [.hashDirective],
        keywords: CodeGrammarTables.mslKeywords, builtinTypes: CodeGrammarTables.shaderTypes
      )
    case .glsl:
      return LanguageGrammar(
        lineComment: .doubleSlash, blockComment: .cStyle, strings: [.doubleQuote],
        attributes: [.hashDirective],
        keywords: CodeGrammarTables.glslKeywords, builtinTypes: CodeGrammarTables.shaderTypes
      )
    case .regex: return LanguageGrammar(specialMode: .regex, pascalCaseIsType: false)
    case .diff: return LanguageGrammar(specialMode: .diff, pascalCaseIsType: false)
    case .csv: return LanguageGrammar(specialMode: .csv, pascalCaseIsType: false)
    default: return LanguageGrammar(pascalCaseIsType: false)
    }
  }
}
