extension PackageOptions {
  /// Parses CLI arguments passed after `serena package` and validates identifiers and paths.
  public static func parse(_ arguments: [String]) throws(PackageError) -> PackageOptions {
    var options = PackageOptions()
    var index = 0
    while index < arguments.count {
      let token = arguments[index]
      index += 1
      let (flag, inlineValue) = Self.splitFlag(token)
      try Self.applyFlag(
        flag,
        inlineValue: inlineValue,
        tokens: arguments,
        index: &index,
        into: &options
      )
    }
    if !options.showHelp {
      try options.validate()
    }
    return options
  }

  /// Validates all configured names, bundle identifiers, versions, and filesystem paths.
  public func validate() throws(PackageError) {
    if let product {
      try Self.validateSafeName(product, field: "product name")
    }
    if let displayName {
      try Self.validateSafeName(displayName, field: "display name")
    }
    if let bundleIdentifier {
      try Self.validateBundleIdentifier(bundleIdentifier)
    }
    try Self.validateVersion(version, field: "version")
    try Self.validateVersion(buildNumber, field: "build number")
    try Self.validateFilePath(outputDirectory, field: "output directory")
    try Self.validateFilePath(packagePath, field: "package")
    if let prebuiltBinaryPath {
      try Self.validateFilePath(prebuiltBinaryPath, field: "prebuilt binary")
    }
    if let iconPath {
      try Self.validateFilePath(iconPath, field: "icon")
    }
    if let entitlementsPath {
      try Self.validateFilePath(entitlementsPath, field: "entitlements")
    }
    if let notarizeProfile {
      try Self.validateSafeToken(notarizeProfile, field: "notarize profile")
    }
    if case .identity(let identity) = sign {
      try Self.validateSafeToken(identity, field: "signing identity")
    }
  }

  /// Validates a bundle, display, or product name against empty strings, surrounding whitespace,
  /// and path traversal.
  public static func validateSafeName(
    _ value: String,
    field: String
  ) throws(PackageError) {
    let trimmed = Self.trimASCIIWhitespace(value)
    guard !trimmed.isEmpty else {
      throw .unsafeIdentifier(field: field, value: value, reason: "must not be empty")
    }
    guard trimmed == value else {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must not have leading or trailing whitespace"
      )
    }
    if trimmed == "." || trimmed == ".." || Self.containsDoubleDot(trimmed) {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must not contain path traversal segments"
      )
    }
    if trimmed.hasPrefix(".") || trimmed.hasPrefix("-") {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must not begin with '.' or '-'"
      )
    }
    for byte in value.utf8 {
      if byte == 0 || byte == 0x2F || byte == 0x5C || byte < 0x20 || byte == 0x7F {
        throw .unsafeIdentifier(
          field: field,
          value: value,
          reason: "must not contain path separators, NUL bytes, or control characters"
        )
      }
    }
  }

  /// Validates a reverse-DNS bundle or desktop identifier.
  public static func validateBundleIdentifier(_ value: String) throws(PackageError) {
    guard !value.isEmpty else {
      throw .unsafeIdentifier(field: "bundle identifier", value: value, reason: "must not be empty")
    }
    if value.hasPrefix(".") || value.hasSuffix(".") || value.hasPrefix("-")
      || Self.containsDoubleDot(value)
    {
      throw .unsafeIdentifier(
        field: "bundle identifier",
        value: value,
        reason: "must be a valid reverse-DNS identifier without leading/trailing dots or '..'"
      )
    }
    for byte in value.utf8 {
      let isAlphaNum =
        (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
      let isPunct = byte == 0x2E || byte == 0x2D || byte == 0x5F
      guard isAlphaNum || isPunct else {
        throw .unsafeIdentifier(
          field: "bundle identifier",
          value: value,
          reason: "contains disallowed characters (expected ASCII letters, digits, '.', '-', '_')"
        )
      }
    }
  }

  /// Validates a marketing version or build number string.
  public static func validateVersion(_ value: String, field: String) throws(PackageError) {
    guard !value.isEmpty else {
      throw .unsafeIdentifier(field: field, value: value, reason: "must not be empty")
    }
    if value.hasPrefix("-") || value.hasPrefix(".") || Self.containsDoubleDot(value) {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must not begin with '-' or '.' or contain '..'"
      )
    }
    for byte in value.utf8 {
      let isAlphaNum =
        (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
      let isAllowed = isAlphaNum || byte == 0x2E || byte == 0x2D || byte == 0x2B
      guard isAllowed else {
        throw .unsafeIdentifier(
          field: field,
          value: value,
          reason: "contains disallowed characters (expected ASCII letters, digits, '.', '-', '+')"
        )
      }
    }
  }

  /// Validates a filesystem path against empty strings, leading '-', and control characters.
  public static func validateFilePath(_ path: String, field: String) throws(PackageError) {
    let trimmed = Self.trimASCIIWhitespace(path)
    guard !trimmed.isEmpty else {
      throw .invalidPath(field: field, path: path, reason: "must not be empty")
    }
    if path.hasPrefix("-") || trimmed.hasPrefix("-") {
      throw .invalidPath(
        field: field,
        path: path,
        reason: "must not begin with '-' (use './-...' for a literal leading-dash path)"
      )
    }
    for byte in path.utf8 {
      if byte < 0x20 || byte == 0x7F {
        throw .invalidPath(
          field: field,
          path: path,
          reason: "must not contain NUL bytes or control characters"
        )
      }
    }
  }

  private static func validateSafeToken(_ value: String, field: String) throws(PackageError) {
    let trimmed = Self.trimASCIIWhitespace(value)
    guard !trimmed.isEmpty else {
      throw .unsafeIdentifier(field: field, value: value, reason: "must not be empty")
    }
    guard trimmed == value else {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must not have leading or trailing whitespace"
      )
    }
    if trimmed.hasPrefix("-") {
      throw .unsafeIdentifier(field: field, value: value, reason: "must not begin with '-'")
    }
    for byte in value.utf8 {
      if byte < 0x20 || byte == 0x7F {
        throw .unsafeIdentifier(
          field: field,
          value: value,
          reason: "must not contain NUL bytes or control characters"
        )
      }
    }
  }

  private static func containsDoubleDot(_ text: String) -> Bool {
    let bytes = Array(text.utf8)
    guard bytes.count >= 2 else { return false }
    for i in 0..<(bytes.count - 1) where bytes[i] == 0x2E && bytes[i + 1] == 0x2E {
      return true
    }
    return false
  }
}

extension PackageOptions {
  private static func splitFlag(_ token: String) -> (flag: String, inlineValue: String?) {
    guard token.hasPrefix("--"), let eqIndex = token.firstIndex(of: "=") else {
      return (token, nil)
    }
    let flag = String(token[..<eqIndex])
    let value = String(token[token.index(after: eqIndex)...])
    return (flag, value)
  }

  private static func consumeValue(
    flag: String,
    inlineValue: String?,
    tokens: [String],
    index: inout Int
  ) throws(PackageError) -> String {
    let raw: String
    if let inlineValue {
      raw = inlineValue
    } else {
      guard index < tokens.count else {
        throw .missingValue(flag: flag)
      }
      raw = tokens[index]
      index += 1
    }
    guard !raw.isEmpty else {
      throw .emptyValue(flag: flag)
    }
    return raw
  }

  private static func rejectInlineValue(
    flag: String,
    inlineValue: String?
  ) throws(PackageError) {
    if inlineValue != nil {
      throw .unknownFlag("\(flag)=...")
    }
  }

  private static func applyFlag(
    _ flag: String,
    inlineValue: String?,
    tokens: [String],
    index: inout Int,
    into options: inout PackageOptions
  ) throws(PackageError) {
    switch flag {
    case "--help", "-h":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      options.showHelp = true
    case "--strip":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      options.strip = true
    case "--no-strip":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      options.strip = false
    case "--universal":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      options.universal = true
    case "--static-swift-stdlib":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      options.staticSwiftStdlib = true
    case "--gui-subsystem":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      options.guiSubsystem = true
    case "--verify":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      options.verify = true
    case "--no-verify":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      options.verify = false
    case "--dry-run":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      options.dryRun = true
    default:
      try Self.applyValueFlag(
        flag,
        inlineValue: inlineValue,
        tokens: tokens,
        index: &index,
        into: &options
      )
    }
  }

  private static func applyValueFlag(
    _ flag: String,
    inlineValue: String?,
    tokens: [String],
    index: inout Int,
    into options: inout PackageOptions
  ) throws(PackageError) {
    switch flag {
    case "--product":
      options.product = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--format":
      let raw = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
      guard let parsed = PackageFormat(rawValue: raw.lowercased()) else {
        throw .invalidFormat(raw)
      }
      options.format = parsed
    case "--output":
      options.outputDirectory = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--package-path":
      options.packagePath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--binary":
      options.prebuiltBinaryPath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--bundle-id":
      options.bundleIdentifier = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--display-name":
      options.displayName = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--version":
      options.version = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--build":
      options.buildNumber = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--icon":
      options.iconPath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--sign":
      let raw = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
      options.sign = Self.parseSignMode(raw)
    case "--entitlements":
      options.entitlementsPath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--notarize-profile":
      options.notarizeProfile = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    default:
      if flag.hasPrefix("-") {
        throw .unknownFlag(flag)
      }
      throw .unexpectedArgument(flag)
    }
  }

  private static func parseSignMode(_ raw: String) -> CodeSignMode {
    let lowered = raw.lowercased()
    if lowered == "none" {
      return .none
    }
    if raw == "-" || lowered == "ad-hoc" || lowered == "adhoc" {
      return .adHoc
    }
    return .identity(raw)
  }

  private static func trimASCIIWhitespace(_ text: String) -> String {
    let bytes = Array(text.utf8)
    var start = 0
    var end = bytes.count
    while start < end && Self.isASCIIWhitespace(bytes[start]) {
      start += 1
    }
    while end > start && Self.isASCIIWhitespace(bytes[end - 1]) {
      end -= 1
    }
    return String(decoding: bytes[start..<end], as: UTF8.self)
  }

  private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
  }
}
