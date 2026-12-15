private import SerenaCore

extension PackageOptions {
  /// Validates all configured names, bundle identifiers, versions, URLs, and filesystem paths.
  package func validate() throws(PackageError) {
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
    try self.validatePaths()
    try self.validateTokensAndURLs()
    try validateMacSigning()
  }

  internal var notarizing: Bool {
    notarizeProfile != nil || notarizeKey != nil
  }

  private func validateMacSigning() throws(PackageError) {
    if let keychainPath {
      try Self.validateFilePath(keychainPath, field: "keychain")
    }
    if case .localDevelopment(let local) = sign {
      try Self.validateSafeToken(local, field: "local development identity")
      guard !notarizing else {
        throw .invalidConfiguration("Local development identities cannot be used for notarization")
      }
    }
    guard notarizeKey != nil || notarizeKeyID != nil || notarizeIssuer != nil else { return }
    guard let notarizeKey, let notarizeKeyID, let notarizeIssuer, notarizeProfile == nil else {
      throw .invalidConfiguration(
        "Use either --notarize-profile or all of --notarize-key, --notarize-key-id, "
          + "and --notarize-issuer"
      )
    }
    try Self.validateFilePath(notarizeKey, field: "notarize key")
    try Self.validateSafeToken(notarizeKeyID, field: "notarize key ID")
    try Self.validateSafeToken(notarizeIssuer, field: "notarize issuer")
  }

  private func validatePaths() throws(PackageError) {
    try Self.validateFilePath(outputDirectory, field: "output directory")
    try Self.validateFilePath(packagePath, field: "package")
    if let prebuiltBinaryPath {
      try Self.validateFilePath(prebuiltBinaryPath, field: "prebuilt binary")
    }
    if let manifestPath {
      try Self.validateFilePath(manifestPath, field: "manifest")
    }
    if let iconPath {
      try Self.validateFilePath(iconPath, field: "icon")
    }
    if let infoPlistPath {
      try Self.validateFilePath(infoPlistPath, field: "info-plist")
    }
    if let assetCatalogPath {
      try Self.validateFilePath(assetCatalogPath, field: "asset-catalog")
    }
    if let masProfilePath {
      try Self.validateFilePath(masProfilePath, field: "mas-profile")
    }
    if let entitlementsPath {
      try Self.validateFilePath(entitlementsPath, field: "entitlements")
    }
  }

  private func validateTokensAndURLs() throws(PackageError) {
    for trait in traits {
      try Self.validateTraitName(trait)
    }
    if let notarizeProfile {
      try Self.validateSafeToken(notarizeProfile, field: "notarize profile")
    }
    if case .identity(let identity) = sign {
      try Self.validateSafeToken(identity, field: "signing identity")
    }
    if let installerSignIdentity {
      try Self.validateSafeToken(installerSignIdentity, field: "installer signing identity")
    }
    try Self.validateHTTPURL(timestampURL, field: "timestamp URL")
    if let sparkleFeedURL {
      try Self.validateHTTPURL(sparkleFeedURL, field: "Sparkle feed URL")
    }
  }

  /// Validates a SwiftPM trait identifier against empty values, leading `-`, and unsafe characters.
  package static func validateTraitName(_ name: String) throws(PackageError) {
    let trimmed = name.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty, trimmed == name else {
      throw .unsafeIdentifier(
        field: "trait name",
        value: name,
        reason: "must not be empty or contain surrounding whitespace"
      )
    }
    if name.hasPrefix("-") {
      throw .unsafeIdentifier(field: "trait name", value: name, reason: "must not begin with '-'")
    }
    for byte in name.utf8 {
      let isAlphaNum =
        (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
      let isAllowed = isAlphaNum || byte == 0x5F || byte == 0x2D || byte == 0x2E
      guard isAllowed else {
        throw .unsafeIdentifier(
          field: "trait name",
          value: name,
          reason: "contains disallowed characters (expected ASCII letters, digits, '_', '-', '.')"
        )
      }
    }
  }

  /// Validates a bundle, display, or product name against empty strings, surrounding whitespace,
  /// and path traversal.
  package static func validateSafeName(
    _ value: String,
    field: String
  ) throws(PackageError) {
    let trimmed = value.trimmingASCIIWhitespace()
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
  package static func validateBundleIdentifier(_ value: String) throws(PackageError) {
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
  package static func validateVersion(_ value: String, field: String) throws(PackageError) {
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
  package static func validateFilePath(_ path: String, field: String) throws(PackageError) {
    let trimmed = path.trimmingASCIIWhitespace()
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

  /// Validates that `value` is a strict `http://` or `https://` URL with a non-empty host and no
  /// whitespace, quotes, or control characters.
  package static func validateHTTPURL(_ value: String, field: String) throws(PackageError) {
    let trimmed = value.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty, trimmed == value else {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must not be empty or contain surrounding whitespace"
      )
    }
    for byte in value.utf8 {
      if byte <= 0x20 || byte == 0x7F || byte == 0x22 || byte == 0x27 || byte == 0x3C
        || byte == 0x3E
      {
        throw .unsafeIdentifier(
          field: field,
          value: value,
          reason: "must not contain whitespace, quotes, angle brackets, or control characters"
        )
      }
    }
    let lowered = value.lowercased()
    let rest: Substring
    if lowered.hasPrefix("https://") {
      rest = value.dropFirst(8)
    } else if lowered.hasPrefix("http://") {
      rest = value.dropFirst(7)
    } else {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must use an 'http://' or 'https://' URL scheme"
      )
    }
    let host = rest.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
    guard !host.isEmpty && !host.hasPrefix(":") else {
      throw .unsafeIdentifier(
        field: field,
        value: value,
        reason: "must include a non-empty host after scheme"
      )
    }
  }

  /// Validates an opaque non-flag token such as a signing identity or keychain profile name.
  internal static func validateSafeToken(_ value: String, field: String) throws(PackageError) {
    let trimmed = value.trimmingASCIIWhitespace()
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
