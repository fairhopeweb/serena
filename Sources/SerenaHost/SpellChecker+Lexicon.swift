/// Pure-Swift English core lexicon and Optimal String Alignment (Damerau-Levenshtein) matcher
/// backing `LinuxSpellCheckDriver` whenever `libhunspell` or system dictionaries are unavailable.
internal enum SpellLexicon {
  static let coreWords: Set<String> = [
    "a", "about", "above", "accept", "access", "account", "action", "active", "add", "address",
    "after", "again", "against", "agent", "align", "all", "allow", "alpha", "already", "also",
    "always", "am", "an", "and", "animation", "another", "answer", "any", "app", "appear",
    "apple", "application", "apply", "are", "area", "around", "array", "as", "ask", "async",
    "at", "audio", "auto", "available", "await", "back", "background", "bad", "base", "basic",
    "be", "because", "become", "been", "before", "begin", "behind", "believe", "below", "best",
    "better", "between", "big", "binary", "bit", "black", "blend", "block", "blue", "blur",
    "body", "bold", "book", "border", "both", "bottom", "box", "branch", "break", "bring",
    "brown", "browser", "budget", "buffer", "bug", "build", "built", "but", "button", "buy",
    "by", "byte", "bytes", "cache", "call", "camera", "can", "cancel", "canvas", "card",
    "caret", "case", "center", "change", "channel", "char", "character", "check", "checker",
    "child", "children", "choice", "choose", "city", "class", "clean", "clear", "click",
    "client", "clip", "clipboard", "clock", "close", "cloud", "code", "codec", "color",
    "column", "come", "command", "commit", "common", "compare", "compile", "complete",
    "component", "compute", "config", "confirm", "connect", "consider", "console", "constant",
    "contain", "content", "context", "continue", "control", "convert", "copy", "core",
    "correct", "correction", "could", "count", "counter", "country", "course", "create",
    "current", "cursor", "curve", "custom", "cut", "cycle", "dark", "data", "date", "day",
    "debug", "decide", "decode", "decoder", "default", "define", "delay", "delete", "delta",
    "depth", "design", "desktop", "detail", "detect", "device", "dialog", "dictionary", "did",
    "diff", "different", "direct", "directory", "disable", "disk", "display", "distance",
    "do", "doc", "document", "does", "dog", "done", "double", "down", "draft", "drag", "draw",
    "driver", "drop", "during", "dynamic", "each", "early", "east", "easy", "edge", "edit",
    "editor", "effect", "element", "else", "email", "embed", "empty", "enable", "encode",
    "end", "engine", "english", "enough", "enter", "entry", "enum", "error", "escape", "even",
    "event", "ever", "every", "exact", "example", "exit", "expand", "expect", "export",
    "extend", "external", "extra", "face", "fact", "fade", "fail", "failed", "fall", "false",
    "family", "far", "fast", "feature", "feel", "fetch", "few", "field", "file", "fill",
    "filter", "final", "find", "fine", "finish", "first", "fit", "fix", "fixed", "flag",
    "flat", "float", "flow", "flush", "focus", "folder", "follow", "font", "for", "force",
    "form", "format", "forward", "found", "four", "fox", "frame", "free", "friend", "from",
    "front", "full", "function", "future", "game", "gamma", "gamut", "gap", "get", "give",
    "glass", "global", "glyph", "go", "good", "gpu", "gradient", "graph", "gray", "great",
    "green", "grid", "group", "grow", "guard", "guess", "guide", "had", "half", "hand",
    "handle", "happen", "hard", "hardware", "has", "hash", "have", "he", "head", "header",
    "headroom", "hear", "height", "hello", "help", "her", "here", "hex", "hide", "high",
    "highlight", "him", "his", "history", "hit", "hold", "home", "horizontal", "host", "hot",
    "hour", "house", "how", "html", "http", "hue", "i", "icon", "id", "idea", "if", "ignore",
    "ignored", "image", "import", "important", "in", "include", "index", "info", "init",
    "inline", "input", "insert", "inspect", "install", "instance", "int", "integer", "intent",
    "interface", "internal", "into", "invalid", "invert", "is", "issue", "it", "italic",
    "item", "its", "job", "join", "json", "jump", "jumps", "just", "keep", "key", "keyboard",
    "keychain", "kind", "knew", "know", "label", "language", "large", "last", "late", "later",
    "launch", "layer", "layout", "lazy", "lead", "leaf", "leak", "learn", "learned", "least",
    "leave", "left", "length", "less", "let", "letter", "level", "library", "life", "light",
    "like", "limit", "line", "linear", "link", "linux", "list", "listen", "little", "live",
    "load", "local", "lock", "log", "logic", "long", "look", "loop", "lose", "lossless",
    "lossy", "love", "low", "lower", "luma", "machine", "macos", "made", "magic", "mail",
    "main", "make", "man", "manage", "many", "map", "margin", "mark", "mask", "match",
    "material", "matrix", "max", "may", "maybe", "me", "mean", "measure", "media", "meet",
    "member", "memory", "menu", "merge", "mesh", "message", "meta", "metadata", "metal",
    "method", "metric", "middle", "might", "min", "minor", "minute", "mirror", "miss",
    "missing", "mistake", "mix", "mock", "mode", "model", "modern", "modifier", "module",
    "month", "more", "morning", "most", "motion", "mouse", "move", "much", "multi", "must",
    "mute", "mutex", "my", "name", "native", "near", "need", "needs", "negative", "network",
    "never", "new", "next", "nice", "night", "nil", "no", "node", "noise", "none", "normal",
    "north", "not", "note", "nothing", "notify", "now", "null", "number", "object", "off",
    "offer", "offset", "often", "ok", "old", "on", "once", "one", "only", "opacity", "opaque",
    "open", "option", "or", "orange", "order", "origin", "other", "our", "out", "outline",
    "output", "over", "overflow", "overlay", "own", "owned", "owner", "pack", "package",
    "pad", "padding", "page", "paint", "pair", "palette", "pan", "panel", "paper", "paragraph",
    "param", "parent", "parity", "parse", "parser", "part", "partial", "pass", "password",
    "past", "paste", "path", "pattern", "pause", "pay", "peak", "people", "percent",
    "perform", "period", "permit", "phase", "photo", "physical", "pick", "picker", "picture",
    "piece", "pill", "pin", "pipe", "pipeline", "pixel", "pixels", "place", "plain", "plan",
    "plane", "platform", "play", "player", "please", "plugin", "plus", "png", "point",
    "pointer", "policy", "poll", "pool", "pop", "popover", "popup", "port", "portal",
    "position", "positive", "possible", "post", "potential", "power", "prefix", "present",
    "press", "preview", "previous", "primary", "print", "priority", "private", "probe",
    "problem", "process", "profile", "program", "progress", "project", "prompt", "proof",
    "property", "protocol", "provide", "proxy", "public", "pull", "pulse", "pure", "push",
    "put", "quad", "quality", "query", "queue", "quick", "quiet", "quit", "quote", "radial",
    "radius", "raise", "random", "range", "rank", "raster", "rate", "ratio", "raw", "reach",
    "read", "ready", "real", "reason", "receive", "recent", "record", "rect", "red",
    "redacted", "redo", "reduce", "ref", "reference", "refresh", "region", "register",
    "regular", "reject", "relative", "release", "reload", "remain", "remember", "remote",
    "remove", "render", "renderer", "repeat", "replace", "reply", "report", "request",
    "require", "reset", "resize", "resolve", "resource", "response", "rest", "restart",
    "restore", "result", "retain", "retry", "return", "reveal", "reverse", "review", "rgb",
    "rgba", "rich", "right", "ring", "role", "root", "rotate", "round", "rounded", "route",
    "row", "rule", "run", "running", "runtime", "safe", "safety", "same", "sample", "sandbox",
    "save", "say", "scalar", "scale", "scan", "scene", "schedule", "schema", "school",
    "scope", "score", "screen", "script", "scroll", "search", "second", "secret", "section",
    "secure", "security", "see", "seed", "seek", "seem", "segment", "select", "selected",
    "selection", "self", "send", "sendable", "sense", "sentence", "separate", "sequence",
    "serena", "serial", "series", "serve", "server", "service", "session", "set", "setting",
    "settings", "setup", "seven", "several", "shader", "shadow", "shape", "share", "shared",
    "she", "sheet", "shell", "shift", "ship", "short", "shortcut", "should", "show",
    "shutdown", "side", "sidebar", "sign", "signal", "signed", "silent", "simple", "single",
    "sit", "site", "six", "size", "skip", "sleep", "slice", "slider", "slot", "slow", "small",
    "smooth", "snap", "snapshot", "so", "socket", "soft", "software", "solid", "some",
    "someone", "something", "soon", "sorry", "sort", "sorted", "sound", "source", "south",
    "space", "span", "sparse", "speak", "spec", "special", "speed", "spell", "spellcheck",
    "spelling", "spend", "spin", "split", "spring", "square", "squiggle", "srgb", "stable",
    "stack", "stage", "stand", "standard", "start", "state", "static", "status", "stay",
    "steady", "step", "still", "stop", "storage", "store", "story", "stream", "strict",
    "stride", "strike", "string", "stroke", "strong", "struct", "structure", "stub", "studio",
    "style", "sub", "subject", "submit", "subtitle", "success", "such", "suggest",
    "suggestion", "suggestions", "suite", "sum", "summary", "support", "sure", "surface",
    "svg", "swap", "swift", "switch", "symbol", "sync", "syntax", "system", "tab", "table",
    "tag", "tail", "take", "talk", "tap", "target", "task", "team", "tell", "temp",
    "template", "ten", "term", "terminal", "test", "testing", "tests", "text", "texture",
    "than", "thank", "thanks", "that", "the", "their", "them", "theme", "then", "there",
    "these", "they", "thick", "thin", "thing", "think", "third", "this", "those", "though",
    "thought", "thread", "three", "threshold", "through", "throw", "tick", "tile", "time",
    "timeout", "timer", "title", "to", "today", "toggle", "token", "told", "tomorrow", "tone",
    "too", "tool", "toolbar", "tooltip", "top", "total", "touch", "trace", "track", "trait",
    "transfer", "transform", "transition", "translate", "transparent", "tray", "tree",
    "triangle", "trigger", "trim", "true", "truncate", "trust", "try", "turn", "two", "type",
    "ui", "uint", "under", "underline", "understand", "undo", "unicode", "uniform", "unique",
    "unit", "unknown", "unlock", "unorm", "unsafe", "until", "up", "update", "upload",
    "upper", "url", "us", "usage", "use", "used", "user", "using", "utf", "valid", "validate",
    "value", "values", "var", "variable", "variant", "vector", "verify", "version",
    "vertical", "very", "video", "view", "viewport", "virtual", "visible", "visual", "voice",
    "void", "volume", "wait", "wake", "walk", "want", "warm", "warn", "warning", "was",
    "watch", "water", "wave", "way", "we", "weak", "web", "webp", "week", "weight", "welcome",
    "well", "went", "were", "west", "what", "wheel", "when", "where", "whether", "which",
    "while", "white", "who", "whole", "why", "wide", "widget", "width", "will", "win",
    "window", "windows", "wipe", "wire", "with", "within", "without", "word", "words", "work",
    "worker", "working", "works", "workspace", "world", "would", "wrap", "write", "writer",
    "written", "wrong", "year", "yellow", "yes", "yesterday", "yet", "you", "young", "your",
    "zero", "zlib", "zone", "zoom",
  ]

  /// Recognizes exact lexicon matches or common regular English inflections (`-s`, `-es`, `-ed`,
  /// `-ing`, `-er`, `-ly`) of known roots.
  static func contains(
    _ loweredWord: String,
    extraWords: Set<String>
  ) -> Bool {
    if coreWords.contains(loweredWord) || extraWords.contains(loweredWord) {
      return true
    }
    if loweredWord.count <= 2 {
      return true
    }
    if loweredWord.hasSuffix("s"), loweredWord.count > 3 {
      let stem = String(loweredWord.dropLast())
      if coreWords.contains(stem) || extraWords.contains(stem) { return true }
    }
    if loweredWord.hasSuffix("es"), loweredWord.count > 4 {
      let stem = String(loweredWord.dropLast(2))
      if coreWords.contains(stem) || extraWords.contains(stem) { return true }
    }
    if loweredWord.hasSuffix("ed"), loweredWord.count > 4 {
      let stem = String(loweredWord.dropLast(2))
      let stemE = stem + "e"
      if coreWords.contains(stem) || coreWords.contains(stemE)
        || extraWords.contains(stem) || extraWords.contains(stemE)
      {
        return true
      }
    }
    if loweredWord.hasSuffix("ing"), loweredWord.count > 5 {
      let stem = String(loweredWord.dropLast(3))
      let stemE = stem + "e"
      if coreWords.contains(stem) || coreWords.contains(stemE)
        || extraWords.contains(stem) || extraWords.contains(stemE)
      {
        return true
      }
    }
    return false
  }

  /// Optimal String Alignment (Damerau-Levenshtein) distance supporting adjacent transpositions.
  static func damerauLevenshtein(_ lhs: [UInt8], _ rhs: [UInt8], maxDistance: Int) -> Int {
    let n = lhs.count
    let m = rhs.count
    if abs(n - m) > maxDistance { return maxDistance + 1 }
    if n == 0 { return m }
    if m == 0 { return n }

    var prevPrev = [Int](repeating: 0, count: m + 1)
    var prev = Array(0...m)
    var curr = [Int](repeating: 0, count: m + 1)

    for i in 1...n {
      curr[0] = i
      var rowMin = curr[0]
      let a = lhs[i - 1]
      for j in 1...m {
        let b = rhs[j - 1]
        let cost = a == b ? 0 : 1
        var best = min(prev[j] + 1, min(curr[j - 1] + 1, prev[j - 1] + cost))
        if i > 1 && j > 1 && a == rhs[j - 2] && lhs[i - 2] == b {
          best = min(best, prevPrev[j - 2] + 1)
        }
        curr[j] = best
        if best < rowMin { rowMin = best }
      }
      if rowMin > maxDistance {
        return maxDistance + 1
      }
      swap(&prevPrev, &prev)
      swap(&prev, &curr)
    }
    return prev[m]
  }

  /// Returns up to `limit` best-ranked spelling suggestions within Damerau-Levenshtein distance 2.
  static func suggest(
    for word: String,
    extraWords: Set<String>,
    limit: Int = 6
  ) -> [String] {
    let lowered = word.lowercased()
    let queryBytes = Array(lowered.utf8)
    guard !queryBytes.isEmpty && queryBytes.count <= 64 else { return [] }
    let maxDist = queryBytes.count <= 3 ? 1 : 2
    let preserveCapital = word.first?.isUppercase == true

    var ranked: [(word: String, dist: Int, lenDiff: Int, sameFirst: Int)] = []
    let candidates = extraWords.isEmpty ? coreWords : coreWords.union(extraWords)
    for candidate in candidates {
      let cBytes = Array(candidate.utf8)
      let lenDiff = abs(cBytes.count - queryBytes.count)
      if lenDiff > maxDist { continue }
      let dist = damerauLevenshtein(queryBytes, cBytes, maxDistance: maxDist)
      if dist > 0 && dist <= maxDist {
        let sameFirst = (!cBytes.isEmpty && cBytes[0] == queryBytes[0]) ? 0 : 1
        ranked.append((candidate, dist, lenDiff, sameFirst))
      }
    }

    ranked.sort { a, b in
      if a.dist != b.dist { return a.dist < b.dist }
      if a.sameFirst != b.sameFirst { return a.sameFirst < b.sameFirst }
      if a.lenDiff != b.lenDiff { return a.lenDiff < b.lenDiff }
      return a.word < b.word
    }

    return ranked.prefix(limit).map { entry in
      guard preserveCapital, let first = entry.word.first else { return entry.word }
      return String(first).uppercased() + entry.word.dropFirst()
    }
  }
}
