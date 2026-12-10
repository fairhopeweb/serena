/// Keyword and built-in type tables backing all 55 real `CodeLanguage` grammars.
internal enum CodeGrammarTables {
  static let swiftKeywords: Set<String> = [
    "actor", "any", "as", "associatedtype", "async", "await", "borrowing", "break", "case",
    "catch", "class", "consuming", "continue", "default", "defer", "deinit", "do", "else",
    "enum", "extension", "fallthrough", "false", "fileprivate", "for", "func", "guard", "if",
    "import", "in", "indirect", "infix", "init", "inout", "internal", "is", "isolated", "let",
    "macro", "mutating", "nil", "nonisolated", "nonmutating", "open", "operator", "override",
    "package", "postfix", "precedencegroup", "prefix", "private", "protocol", "public", "repeat",
    "rethrows", "return", "self", "Self", "sending", "some", "static", "struct", "subscript",
    "super", "switch", "throw", "throws", "true", "try", "typealias", "unsafe", "var", "weak",
    "where", "while",
  ]

  static let swiftTypes: Set<String> = [
    "Bool", "Double", "Float", "Int", "Int8", "Int16", "Int32", "Int64", "String", "UInt",
    "UInt8", "UInt16", "UInt32", "UInt64", "Void", "Never",
  ]

  static let rustKeywords: Set<String> = [
    "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum",
    "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move",
    "mut", "pub", "ref", "return", "self", "Self", "static", "struct", "super", "trait", "true",
    "type", "unsafe", "use", "where", "while",
  ]

  static let rustTypes: Set<String> = [
    "bool", "char", "f32", "f64", "i8", "i16", "i32", "i64", "i128", "isize", "str", "u8", "u16",
    "u32", "u64", "u128", "usize",
  ]

  static let tsKeywords: Set<String> = [
    "abstract", "as", "async", "await", "boolean", "break", "case", "catch", "class", "const",
    "continue", "debugger", "declare", "default", "delete", "do", "else", "enum", "export",
    "extends", "false", "finally", "for", "from", "function", "get", "if", "implements", "import",
    "in", "infer", "instanceof", "interface", "is", "keyof", "let", "module", "namespace", "never",
    "new", "null", "number", "object", "of", "override", "private", "protected", "public",
    "readonly", "return", "satisfies", "set", "static", "string", "super", "switch", "symbol",
    "this", "throw", "true", "try", "type", "typeof", "undefined", "unique", "unknown", "var",
    "void", "while", "with", "yield",
  ]

  static let tsTypes: Set<String> = ["bigint", "Promise", "Record", "Partial", "Readonly", "Array"]

  static let jsKeywords: Set<String> = [
    "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger",
    "default", "delete", "do", "else", "export", "extends", "false", "finally", "for", "from",
    "function", "get", "if", "import", "in", "instanceof", "let", "new", "null", "of", "return",
    "set", "static", "super", "switch", "this", "throw", "true", "try", "typeof", "undefined",
    "var", "void", "while", "with", "yield",
  ]

  static let pythonKeywords: Set<String> = [
    "and", "as", "assert", "async", "await", "break", "case", "class", "continue", "def", "del",
    "elif", "else", "except", "False", "finally", "for", "from", "global", "if", "import", "in",
    "is", "lambda", "match", "None", "nonlocal", "not", "or", "pass", "raise", "return", "True",
    "try", "while", "with", "yield",
  ]

  static let pythonTypes: Set<String> = [
    "bool", "bytes", "dict", "float", "frozenset", "int", "list", "object", "set", "str", "tuple",
  ]

  static let goKeywords: Set<String> = [
    "break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough",
    "false", "for", "func", "go", "goto", "if", "import", "interface", "iota", "map", "nil",
    "package", "range", "return", "select", "struct", "switch", "true", "type", "var",
  ]

  static let goTypes: Set<String> = [
    "any", "bool", "byte", "comparable", "complex64", "complex128", "error", "float32", "float64",
    "int", "int8", "int16", "int32", "int64", "rune", "string", "uint", "uint8", "uint16",
    "uint32", "uint64", "uintptr",
  ]

  static let cKeywords: Set<String> = [
    "auto", "break", "case", "const", "continue", "default", "do", "else", "enum", "extern",
    "false", "for", "goto", "if", "inline", "NULL", "register", "restrict", "return", "sizeof",
    "static", "struct", "switch", "true", "typedef", "union", "volatile", "while",
  ]

  static let cTypes: Set<String> = [
    "bool", "char", "double", "float", "int", "int8_t", "int16_t", "int32_t", "int64_t", "long",
    "ptrdiff_t", "short", "signed", "size_t", "ssize_t", "uint8_t", "uint16_t", "uint32_t",
    "uint64_t", "unsigned", "void",
  ]

  static let cppKeywords: Set<String> = cKeywords.union([
    "alignas", "alignof", "catch", "class", "co_await", "co_return", "co_yield", "concept",
    "consteval", "constexpr", "constinit", "decltype", "delete", "explicit", "export", "final",
    "friend", "mutable", "namespace", "new", "noexcept", "nullptr", "operator", "override",
    "private", "protected", "public", "requires", "static_assert", "template", "this", "throw",
    "try", "typename", "using", "virtual",
  ])

  static let objcKeywords: Set<String> = cKeywords.union([
    "BOOL", "Class", "id", "IMP", "in", "inout", "instancetype", "nil", "Nil", "NO", "nullable",
    "nonnull", "out", "SEL", "self", "super", "YES",
  ])

  static let csharpKeywords: Set<String> = [
    "abstract", "as", "async", "await", "base", "break", "case", "catch", "checked", "class",
    "const", "continue", "default", "delegate", "do", "else", "enum", "event", "explicit",
    "extern", "false", "finally", "fixed", "for", "foreach", "get", "goto", "if", "implicit",
    "in", "init", "interface", "internal", "is", "lock", "namespace", "new", "null", "operator",
    "out", "override", "params", "partial", "private", "protected", "public", "readonly",
    "record", "ref", "required", "return", "sealed", "set", "sizeof", "stackalloc", "static",
    "struct", "switch", "this", "throw", "true", "try", "typeof", "unchecked", "unsafe", "using",
    "var", "virtual", "volatile", "when", "where", "while", "yield",
  ]

  static let csharpTypes: Set<String> = [
    "bool", "byte", "char", "decimal", "double", "dynamic", "float", "int", "long", "nint",
    "nuint", "object", "sbyte", "short", "string", "uint", "ulong", "ushort", "void",
  ]

  static let javaKeywords: Set<String> = [
    "abstract", "assert", "break", "case", "catch", "class", "const", "continue", "default", "do",
    "else", "enum", "extends", "false", "final", "finally", "for", "if", "implements", "import",
    "instanceof", "interface", "native", "new", "null", "package", "permits", "private",
    "protected", "public", "record", "return", "sealed", "static", "strictfp", "super", "switch",
    "synchronized", "this", "throw", "throws", "transient", "true", "try", "var", "volatile",
    "while", "yield",
  ]

  static let javaTypes: Set<String> = [
    "boolean", "byte", "char", "double", "float", "int", "long", "short", "void",
  ]

  static let kotlinKeywords: Set<String> = [
    "abstract", "actual", "annotation", "as", "break", "by", "catch", "class", "companion",
    "const", "constructor", "continue", "crossinline", "data", "do", "else", "enum", "expect",
    "external", "false", "final", "finally", "for", "fun", "get", "if", "import", "in", "infix",
    "init", "inline", "inner", "interface", "internal", "is", "lateinit", "noinline", "null",
    "object", "open", "operator", "out", "override", "package", "private", "protected", "public",
    "reified", "return", "sealed", "set", "super", "suspend", "tailrec", "this", "throw", "true",
    "try", "typealias", "val", "var", "vararg", "when", "where", "while",
  ]

  static let kotlinTypes: Set<String> = [
    "Any", "Boolean", "Byte", "Char", "Double", "Float", "Int", "Long", "Nothing", "Short",
    "String", "Unit",
  ]

  static let scalaKeywords: Set<String> = [
    "abstract", "case", "catch", "class", "def", "derives", "do", "else", "enum", "export",
    "extends", "false", "final", "finally", "for", "given", "if", "implicit", "import", "inline",
    "lazy", "match", "new", "null", "object", "opaque", "open", "override", "package", "private",
    "protected", "return", "sealed", "super", "then", "this", "throw", "trait", "true", "try",
    "type", "using", "val", "var", "while", "with", "yield",
  ]

  static let zigKeywords: Set<String> = [
    "addrspace", "align", "allowzero", "and", "anyframe", "asm", "async", "await", "break",
    "catch", "comptime", "const", "continue", "defer", "else", "enum", "errdefer", "error",
    "export", "extern", "false", "fn", "for", "if", "inline", "linksection", "noalias", "nosuspend",
    "null", "opaque", "or", "orelse", "packed", "pub", "resume", "return", "struct", "suspend",
    "switch", "test", "threadlocal", "true", "try", "undefined", "union", "unreachable", "var",
    "volatile", "while",
  ]

  static let zigTypes: Set<String> = [
    "anyerror", "anyopaque", "anytype", "bool", "c_int", "comptime_float", "comptime_int", "f16",
    "f32", "f64", "f128", "i8", "i16", "i32", "i64", "isize", "noreturn", "type", "u8", "u16",
    "u32", "u64", "usize", "void",
  ]
}

extension CodeGrammarTables {
  static let rubyKeywords: Set<String> = [
    "alias", "and", "begin", "break", "case", "class", "def", "defined?", "do", "else", "elsif",
    "end", "ensure", "false", "for", "if", "in", "module", "next", "nil", "not", "or", "private",
    "protected", "public", "redo", "require", "rescue", "retry", "return", "self", "super", "then",
    "true", "undef", "unless", "until", "when", "while", "yield",
  ]

  static let phpKeywords: Set<String> = [
    "abstract", "and", "as", "break", "case", "catch", "class", "clone", "const", "continue",
    "declare", "default", "do", "echo", "else", "elseif", "enum", "extends", "false", "final",
    "finally", "fn", "for", "foreach", "function", "global", "if", "implements", "include",
    "instanceof", "interface", "match", "namespace", "new", "null", "or", "private", "protected",
    "public", "readonly", "require", "return", "static", "switch", "throw", "trait", "true",
    "try", "use", "var", "while", "xor", "yield",
  ]

  static let phpTypes: Set<String> = [
    "array", "bool", "callable", "float", "int", "iterable", "mixed", "never", "object", "string",
    "void",
  ]

  static let luaKeywords: Set<String> = [
    "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in",
    "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while",
  ]

  static let elixirKeywords: Set<String> = [
    "after", "and", "case", "catch", "cond", "def", "defdelegate", "defimpl", "defmacro",
    "defmodule", "defp", "defprotocol", "defstruct", "do", "else", "end", "false", "fn", "if",
    "import", "in", "nil", "not", "or", "quote", "raise", "receive", "require", "rescue", "true",
    "try", "unless", "unquote", "use", "when", "with",
  ]

  static let erlangKeywords: Set<String> = [
    "after", "and", "andalso", "band", "begin", "bnot", "bor", "bsl", "bsr", "bxor", "case",
    "catch", "cond", "div", "end", "false", "fun", "if", "let", "not", "of", "or", "orelse",
    "receive", "rem", "true", "try", "when", "xor",
  ]

  static let haskellKeywords: Set<String> = [
    "as", "case", "class", "data", "default", "deriving", "do", "else", "family", "forall",
    "foreign", "hiding", "if", "import", "in", "infix", "infixl", "infixr", "instance", "let",
    "mdo", "module", "newtype", "of", "proc", "qualified", "rec", "then", "type", "where",
  ]

  static let haskellTypes: Set<String> = [
    "Bool", "Char", "Double", "Either", "Float", "Int", "Integer", "IO", "Maybe", "String",
  ]

  static let ocamlKeywords: Set<String> = [
    "and", "as", "assert", "begin", "class", "constraint", "do", "done", "downto", "else", "end",
    "exception", "external", "false", "for", "fun", "function", "functor", "if", "in", "include",
    "inherit", "lazy", "let", "match", "method", "module", "mutable", "new", "object", "of",
    "open", "or", "private", "rec", "sig", "struct", "then", "to", "true", "try", "type", "val",
    "virtual", "when", "while", "with",
  ]

  static let ocamlTypes: Set<String> = [
    "array", "bool", "bytes", "char", "float", "int", "list", "option", "result", "string", "unit",
  ]

  static let fsharpKeywords: Set<String> = ocamlKeywords.union([
    "abstract", "async", "base", "default", "delegate", "elif", "extern", "finally", "interface",
    "internal", "member", "namespace", "null", "override", "public", "return", "static", "task",
    "upcast", "use", "void", "yield",
  ])

  static let clojureKeywords: Set<String> = [
    "and", "case", "cond", "def", "defmacro", "defmethod", "defmulti", "defn", "defn-",
    "defprotocol", "defrecord", "deftype", "do", "doseq", "dotimes", "false", "fn", "for", "if",
    "if-let", "import", "let", "loop", "new", "nil", "not", "ns", "or", "quote", "recur",
    "require", "set!", "throw", "true", "try", "when", "when-let",
  ]

  static let dartKeywords: Set<String> = [
    "abstract", "as", "assert", "async", "await", "base", "break", "case", "catch", "class",
    "const", "continue", "covariant", "default", "deferred", "do", "else", "enum", "export",
    "extends", "extension", "external", "factory", "false", "final", "finally", "for", "get",
    "hide", "if", "implements", "import", "in", "interface", "is", "late", "library", "mixin",
    "new", "null", "on", "operator", "part", "required", "rethrow", "return", "sealed", "set",
    "show", "static", "super", "switch", "sync", "this", "throw", "true", "try", "typedef", "var",
    "when", "while", "with", "yield",
  ]

  static let dartTypes: Set<String> = [
    "bool", "double", "dynamic", "Future", "int", "List", "Map", "Never", "num", "Object", "Set",
    "Stream", "String", "void",
  ]

  static let juliaKeywords: Set<String> = [
    "abstract", "baremodule", "begin", "break", "catch", "const", "continue", "do", "else",
    "elseif", "end", "export", "false", "finally", "for", "function", "global", "if", "import",
    "in", "isa", "let", "local", "macro", "module", "mutable", "nothing", "primitive", "quote",
    "return", "struct", "true", "try", "type", "using", "where", "while",
  ]

  static let juliaTypes: Set<String> = [
    "Any", "Bool", "Char", "Float32", "Float64", "Int", "Int32", "Int64", "String", "Symbol",
    "UInt8", "Vector",
  ]

  static let rKeywords: Set<String> = [
    "break", "else", "F", "FALSE", "for", "function", "if", "in", "Inf", "NA", "NaN", "next",
    "NULL", "repeat", "return", "T", "TRUE", "while",
  ]

  static let sqlKeywords: Set<String> = [
    "add", "all", "alter", "and", "as", "asc", "between", "by", "case", "check", "column",
    "commit", "constraint", "create", "cross", "default", "delete", "desc", "distinct", "drop",
    "else", "end", "exists", "false", "foreign", "from", "full", "group", "having", "in", "index",
    "inner", "insert", "into", "is", "join", "key", "left", "like", "limit", "not", "null",
    "offset", "on", "or", "order", "outer", "primary", "references", "returning", "right",
    "rollback", "select", "set", "table", "then", "transaction", "true", "union", "unique",
    "update", "values", "view", "when", "where", "with",
  ]

  static let sqlTypes: Set<String> = [
    "bigint", "blob", "bool", "boolean", "char", "date", "decimal", "double", "float", "int",
    "integer", "json", "jsonb", "numeric", "real", "serial", "smallint", "text", "time",
    "timestamp", "uuid", "varchar",
  ]

  static let graphqlKeywords: Set<String> = [
    "directive", "enum", "extend", "false", "fragment", "implements", "input", "interface",
    "mutation", "null", "on", "query", "repeatable", "scalar", "schema", "subscription", "true",
    "type", "union",
  ]

  static let graphqlTypes: Set<String> = ["Boolean", "Float", "ID", "Int", "String"]

  static let cssKeywords: Set<String> = [
    "auto", "block", "flex", "grid", "important", "inherit", "initial", "inline", "none", "revert",
    "solid", "transparent", "unset",
  ]

  static let shellKeywords: Set<String> = [
    "case", "cd", "do", "done", "echo", "elif", "else", "esac", "exit", "export", "false", "fi",
    "for", "function", "if", "in", "local", "readonly", "return", "set", "shift", "source", "then",
    "true", "unset", "until", "while",
  ]

  static let fishKeywords: Set<String> = [
    "and", "begin", "break", "case", "continue", "else", "end", "eval", "exec", "exit", "false",
    "for", "function", "if", "in", "not", "or", "read", "return", "set", "status", "switch",
    "true", "while",
  ]

  static let powershellKeywords: Set<String> = [
    "begin", "break", "catch", "class", "continue", "data", "default", "do", "dynamicparam",
    "else", "elseif", "end", "enum", "exit", "filter", "finally", "for", "foreach", "from",
    "function", "if", "in", "param", "process", "return", "switch", "throw", "trap", "try",
    "until", "using", "while",
  ]

  static let dockerfileKeywords: Set<String> = [
    "add", "arg", "as", "cmd", "copy", "entrypoint", "env", "expose", "from", "healthcheck",
    "label", "maintainer", "onbuild", "run", "shell", "stopsignal", "user", "volume", "workdir",
  ]

  static let makefileKeywords: Set<String> = [
    "define", "else", "endef", "endif", "export", "ifdef", "ifeq", "ifndef", "ifneq", "include",
    "override", "private", "undefine", "unexport", "vpath",
  ]

  static let cmakeKeywords: Set<String> = [
    "add_custom_command", "add_custom_target", "add_definitions", "add_executable", "add_library",
    "add_subdirectory", "add_test", "cmake_minimum_required", "else", "elseif", "endforeach",
    "endfunction", "endif", "endmacro", "endwhile", "find_package", "foreach", "function", "if",
    "include", "install", "list", "macro", "message", "option", "project", "return", "set",
    "string", "target_include_directories", "target_link_libraries", "while",
  ]

  static let nixKeywords: Set<String> = [
    "assert", "builtins", "else", "false", "if", "import", "in", "inherit", "let", "null", "or",
    "rec", "then", "true", "with",
  ]

  static let hclKeywords: Set<String> = [
    "data", "dynamic", "else", "false", "for", "if", "in", "locals", "module", "null", "output",
    "provider", "resource", "terraform", "true", "variable",
  ]

  static let protoKeywords: Set<String> = [
    "edition", "enum", "extend", "extensions", "false", "import", "map", "message", "oneof",
    "option", "optional", "package", "public", "repeated", "required", "reserved", "returns",
    "rpc", "service", "stream", "syntax", "to", "true",
  ]

  static let protoTypes: Set<String> = [
    "bool", "bytes", "double", "fixed32", "fixed64", "float", "int32", "int64", "sfixed32",
    "sfixed64", "sint32", "sint64", "string", "uint32", "uint64",
  ]

  static let wgslKeywords: Set<String> = [
    "alias", "break", "case", "const", "continue", "continuing", "default", "discard", "else",
    "enable", "fallthrough", "false", "fn", "for", "if", "let", "loop", "override", "return",
    "struct", "switch", "true", "var", "while",
  ]

  static let wgslTypes: Set<String> = [
    "array", "atomic", "bool", "f16", "f32", "i32", "mat2x2", "mat3x3", "mat4x4", "ptr",
    "sampler", "texture_2d", "u32", "vec2", "vec2f", "vec3", "vec3f", "vec4", "vec4f",
  ]

  static let mslKeywords: Set<String> = cppKeywords.union([
    "address", "constant", "device", "fragment", "kernel", "metal", "sampler", "thread",
    "threadgroup", "vertex",
  ])

  static let glslKeywords: Set<String> = [
    "attribute", "break", "buffer", "case", "centroid", "coherent", "const", "continue", "default",
    "discard", "do", "else", "false", "flat", "for", "highp", "if", "in", "inout", "invariant",
    "layout", "lowp", "mediump", "noperspective", "out", "patch", "precision", "readonly",
    "restrict", "return", "sample", "shared", "smooth", "struct", "subroutine", "switch", "true",
    "uniform", "varying", "volatile", "while", "writeonly",
  ]

  static let shaderTypes: Set<String> = [
    "bool", "bvec2", "bvec3", "bvec4", "float", "float2", "float3", "float4", "float4x4", "half",
    "half2", "half3", "half4", "int", "int2", "int3", "int4", "ivec2", "ivec3", "ivec4", "mat2",
    "mat3", "mat4", "sampler2D", "texture2d", "uint", "uint2", "uint3", "uint4", "uvec2", "uvec3",
    "uvec4", "vec2", "vec3", "vec4", "void",
  ]
}
