private import SerenaCore
private import SerenaInspector

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// URL scheme declaration for macOS `CFBundleURLTypes` in `serena.json`.
public struct URLSchemeEntry: Codable, Sendable, Equatable {
  public var name: String?
  public var schemes: [String]
  public var role: String?

  public init(name: String? = nil, schemes: [String], role: String? = nil) {
    self.name = name
    self.schemes = schemes
    self.role = role
  }
}

/// Document type association entry for `CFBundleDocumentTypes` and desktop MIME types.
public struct DocumentTypeEntry: Codable, Sendable, Equatable {
  public var name: String
  public var role: String?
  public var extensions: [String]?
  public var contentTypes: [String]?
  public var mimeTypes: [String]?
  public var iconFile: String?

  public init(
    name: String,
    role: String? = nil,
    extensions: [String]? = nil,
    contentTypes: [String]? = nil,
    mimeTypes: [String]? = nil,
    iconFile: String? = nil
  ) {
    self.name = name
    self.role = role
    self.extensions = extensions
    self.contentTypes = contentTypes
    self.mimeTypes = mimeTypes
    self.iconFile = iconFile
  }
}

/// Sparkle auto-update feed configuration in `serena.json`.
public struct SparkleConfig: Codable, Sendable, Equatable {
  public var feedURL: String
  public var publicEDKey: String

  public init(feedURL: String, publicEDKey: String) {
    self.feedURL = feedURL
    self.publicEDKey = publicEDKey
  }
}

/// Declarative `serena.json` application packaging manifest loaded via `--manifest` or
/// auto-discovered in `<packagePath>/serena.json`.
public struct SerenaAppManifest: Codable, Sendable, Equatable {
  public static let defaultFilename: String = "serena.json"

  public var name: String?
  public var product: String?
  public var displayName: String?
  public var bundleId: String?
  public var version: String?
  public var build: String?
  public var icon: String?
  public var minimumOSVersion: String?
  public var category: String?
  public var lsUIElement: Bool?
  public var urlSchemes: [URLSchemeEntry]?
  public var documentTypes: [DocumentTypeEntry]?
  public var privacyDescriptions: [String: String]?
  public var sparkle: SparkleConfig?
  public var entitlements: String?
  public var infoPlistMerge: String?
  public var assetCatalog: String?
  public var masProfile: String?
  public var installerSign: String?
  public var timestampURL: String?
  public var summary: String?
  public var license: String?
  public var homepage: String?
  public var desktopCategories: [String]?
  public var startupWMClass: String?
  public var traits: [String]?
  public var disableDefaultTraits: Bool?
  public var staticSwiftStdlib: Bool?
  public var guiSubsystem: Bool?
  public var windowsPublisher: String?
  public var copyright: String?

  public init(
    name: String? = nil,
    product: String? = nil,
    displayName: String? = nil,
    bundleId: String? = nil,
    version: String? = nil,
    build: String? = nil,
    icon: String? = nil,
    minimumOSVersion: String? = nil,
    category: String? = nil,
    lsUIElement: Bool? = nil,
    urlSchemes: [URLSchemeEntry]? = nil,
    documentTypes: [DocumentTypeEntry]? = nil,
    privacyDescriptions: [String: String]? = nil,
    sparkle: SparkleConfig? = nil,
    entitlements: String? = nil,
    infoPlistMerge: String? = nil,
    assetCatalog: String? = nil,
    masProfile: String? = nil,
    installerSign: String? = nil,
    timestampURL: String? = nil,
    summary: String? = nil,
    license: String? = nil,
    homepage: String? = nil,
    desktopCategories: [String]? = nil,
    startupWMClass: String? = nil,
    traits: [String]? = nil,
    disableDefaultTraits: Bool? = nil,
    staticSwiftStdlib: Bool? = nil,
    guiSubsystem: Bool? = nil,
    windowsPublisher: String? = nil,
    copyright: String? = nil
  ) {
    self.name = name
    self.product = product
    self.displayName = displayName
    self.bundleId = bundleId
    self.version = version
    self.build = build
    self.icon = icon
    self.minimumOSVersion = minimumOSVersion
    self.category = category
    self.lsUIElement = lsUIElement
    self.urlSchemes = urlSchemes
    self.documentTypes = documentTypes
    self.privacyDescriptions = privacyDescriptions
    self.sparkle = sparkle
    self.entitlements = entitlements
    self.infoPlistMerge = infoPlistMerge
    self.assetCatalog = assetCatalog
    self.masProfile = masProfile
    self.installerSign = installerSign
    self.timestampURL = timestampURL
    self.summary = summary
    self.license = license
    self.homepage = homepage
    self.desktopCategories = desktopCategories
    self.startupWMClass = startupWMClass
    self.traits = traits
    self.disableDefaultTraits = disableDefaultTraits
    self.staticSwiftStdlib = staticSwiftStdlib
    self.guiSubsystem = guiSubsystem
    self.windowsPublisher = windowsPublisher
    self.copyright = copyright
  }

  /// Parses and strictly validates a `serena.json` payload, rejecting unknown keys and bad types.
  public static func parse(_ jsonText: String) throws(PackageError) -> SerenaAppManifest {
    let root: JSONValue
    do {
      root = try JSONValue.parse(jsonText)
    } catch {
      throw .manifestParseFailed(reason: "invalid JSON: \(error)")
    }
    try Self.validateStrictJSONStructure(root)

    let manifest: SerenaAppManifest
    do {
      manifest = try JSONDecoder().decode(SerenaAppManifest.self, from: Data(jsonText.utf8))
    } catch {
      throw .manifestParseFailed(reason: "schema decode error: \(error)")
    }
    try manifest.validate()
    return manifest
  }

  /// Loads and validates a `serena.json` manifest from `path`.
  public static func load(from path: String) throws(PackageError) -> SerenaAppManifest {
    try PackageOptions.validateFilePath(path, field: "manifest")
    guard PackageFileSystem.isRegularFile(at: path) else {
      throw .manifestParseFailed(reason: "manifest file not found at '\(path)'")
    }
    let bytes = try PackageFileSystem.readBytes(at: path)
    guard let text = String(validating: bytes, as: UTF8.self) else {
      throw .manifestParseFailed(reason: "manifest at '\(path)' is not valid UTF-8")
    }
    return try Self.parse(text)
  }

  /// Auto-discovers and loads `<packagePath>/serena.json` if present; returns `nil` when absent.
  public static func discover(
    in packagePath: String
  ) throws(PackageError) -> (manifest: SerenaAppManifest, path: String)? {
    let candidate = PackageFileSystem.joinPath(packagePath, Self.defaultFilename)
    guard PackageFileSystem.isRegularFile(at: candidate) else {
      return nil
    }
    let loaded = try Self.load(from: candidate)
    return (loaded, candidate)
  }

  /// Validates all populated manifest identifiers, versions, paths, traits, and nested entries.
  public func validate() throws(PackageError) {
    if let name {
      try PackageOptions.validateSafeName(name, field: "manifest name")
    }
    if let product {
      try PackageOptions.validateSafeName(product, field: "manifest product")
    }
    if let displayName {
      try PackageOptions.validateSafeName(displayName, field: "manifest displayName")
    }
    if let bundleId {
      try PackageOptions.validateBundleIdentifier(bundleId)
    }
    if let version {
      try PackageOptions.validateVersion(version, field: "manifest version")
    }
    if let build {
      try PackageOptions.validateVersion(build, field: "manifest build")
    }
    if let minimumOSVersion {
      try PackageOptions.validateVersion(minimumOSVersion, field: "manifest minimumOSVersion")
    }
    try Self.validatePathsAndMetadata(self)
    try Self.validateNestedEntries(self)
  }
}

extension SerenaAppManifest {
  private static let allowedRootKeys: Set<String> = [
    "$schema",
    "name",
    "product",
    "displayName",
    "bundleId",
    "version",
    "build",
    "icon",
    "minimumOSVersion",
    "category",
    "lsUIElement",
    "urlSchemes",
    "documentTypes",
    "privacyDescriptions",
    "sparkle",
    "entitlements",
    "infoPlistMerge",
    "assetCatalog",
    "masProfile",
    "installerSign",
    "timestampURL",
    "summary",
    "license",
    "homepage",
    "desktopCategories",
    "startupWMClass",
    "traits",
    "disableDefaultTraits",
    "staticSwiftStdlib",
    "guiSubsystem",
    "windowsPublisher",
    "copyright",
  ]

  private static let allowedURLSchemeKeys: Set<String> = ["name", "schemes", "role"]
  private static let allowedDocumentTypeKeys: Set<String> = [
    "name", "role", "extensions", "contentTypes", "mimeTypes", "iconFile",
  ]
  private static let allowedSparkleKeys: Set<String> = ["feedURL", "publicEDKey"]

  private static func validateStrictJSONStructure(_ root: JSONValue) throws(PackageError) {
    guard let object = root.objectValue else {
      throw .manifestParseFailed(reason: "serena.json root must be a JSON object")
    }
    for key in object.keys.sorted() where !Self.allowedRootKeys.contains(key) {
      throw .manifestParseFailed(reason: "unknown key '\(key)' in serena.json")
    }
    if let schemaVal = object["$schema"], schemaVal != .null {
      guard schemaVal.stringValue != nil else {
        throw .manifestParseFailed(reason: "'$schema' must be a JSON string")
      }
    }
    if let sparkleVal = object["sparkle"], sparkleVal != .null {
      guard let sparkleObj = sparkleVal.objectValue else {
        throw .manifestParseFailed(reason: "'sparkle' must be a JSON object")
      }
      for key in sparkleObj.keys.sorted() where !Self.allowedSparkleKeys.contains(key) {
        throw .manifestParseFailed(reason: "unknown key 'sparkle.\(key)' in serena.json")
      }
    }
    if let schemesVal = object["urlSchemes"], schemesVal != .null {
      try Self.validateObjectArrayKeys(
        schemesVal,
        field: "urlSchemes",
        allowedKeys: Self.allowedURLSchemeKeys
      )
    }
    if let docsVal = object["documentTypes"], docsVal != .null {
      try Self.validateObjectArrayKeys(
        docsVal,
        field: "documentTypes",
        allowedKeys: Self.allowedDocumentTypeKeys
      )
    }
  }

  private static func validateObjectArrayKeys(
    _ value: JSONValue,
    field: String,
    allowedKeys: Set<String>
  ) throws(PackageError) {
    guard let items = value.arrayValue else {
      throw .manifestParseFailed(reason: "'\(field)' must be a JSON array")
    }
    for (index, item) in items.enumerated() {
      guard let obj = item.objectValue else {
        throw .manifestParseFailed(reason: "'\(field)[\(index)]' must be a JSON object")
      }
      for key in obj.keys.sorted() where !allowedKeys.contains(key) {
        throw .manifestParseFailed(reason: "unknown key '\(field)[\(index)].\(key)' in serena.json")
      }
    }
  }

  private static func validatePathsAndMetadata(_ manifest: SerenaAppManifest) throws(PackageError) {
    if let icon = manifest.icon {
      try PackageOptions.validateFilePath(icon, field: "manifest icon")
    }
    if let entitlements = manifest.entitlements {
      try PackageOptions.validateFilePath(entitlements, field: "manifest entitlements")
    }
    if let infoPlistMerge = manifest.infoPlistMerge {
      try PackageOptions.validateFilePath(infoPlistMerge, field: "manifest infoPlistMerge")
    }
    if let assetCatalog = manifest.assetCatalog {
      try PackageOptions.validateFilePath(assetCatalog, field: "manifest assetCatalog")
    }
    if let masProfile = manifest.masProfile {
      try PackageOptions.validateFilePath(masProfile, field: "manifest masProfile")
    }
    if let installerSign = manifest.installerSign {
      try PackageOptions.validateSafeToken(installerSign, field: "manifest installerSign")
    }
    if let timestampURL = manifest.timestampURL {
      try PackageOptions.validateHTTPURL(timestampURL, field: "manifest timestampURL")
    }
    if let summary = manifest.summary {
      try Self.validateSingleLineText(summary, field: "summary")
    }
    if let license = manifest.license {
      try Self.validateSingleLineText(license, field: "license")
    }
    if let homepage = manifest.homepage {
      try PackageOptions.validateHTTPURL(homepage, field: "manifest homepage")
    }
    if let traits = manifest.traits {
      for trait in traits {
        try PackageOptions.validateTraitName(trait)
      }
    }
    if let category = manifest.category {
      try Self.validateSingleLineText(category, field: "category")
    }
    if let wmClass = manifest.startupWMClass {
      try Self.validateSingleLineText(wmClass, field: "startupWMClass")
    }
    if let categories = manifest.desktopCategories {
      for entry in categories {
        try Self.validateSingleLineText(
          entry,
          field: "desktopCategories entry",
          forbiddenBytes: [0x3B]
        )
      }
    }
    if let publisher = manifest.windowsPublisher {
      try Self.validateNonEmptyText(publisher, field: "windowsPublisher")
    }
    if let copyright = manifest.copyright {
      try Self.validateNonEmptyText(copyright, field: "copyright")
    }
  }

  private static func validateNestedEntries(_ manifest: SerenaAppManifest) throws(PackageError) {
    if let sparkle = manifest.sparkle {
      try PackageOptions.validateHTTPURL(sparkle.feedURL, field: "sparkle.feedURL")
      try Self.validateSingleLineText(sparkle.publicEDKey, field: "sparkle.publicEDKey")
    }
    if let urlSchemes = manifest.urlSchemes {
      for entry in urlSchemes {
        try Self.validateURLSchemeEntry(entry)
      }
    }
    if let documentTypes = manifest.documentTypes {
      for doc in documentTypes {
        try Self.validateDocumentTypeEntry(doc)
      }
    }
    if let privacy = manifest.privacyDescriptions {
      for (key, value) in privacy {
        try Self.validateSingleLineText(key, field: "privacyDescriptions key")
        try Self.validateNonEmptyText(value, field: "privacyDescriptions['\(key)']")
      }
    }
  }

  private static func validateURLSchemeEntry(_ entry: URLSchemeEntry) throws(PackageError) {
    if let name = entry.name {
      try Self.validateSingleLineText(name, field: "urlSchemes.name")
    }
    if let role = entry.role {
      try Self.validateSingleLineText(role, field: "urlSchemes.role")
    }
    guard !entry.schemes.isEmpty else {
      throw .manifestParseFailed(reason: "urlSchemes entry must list at least one scheme")
    }
    for scheme in entry.schemes {
      try Self.validateSingleLineText(scheme, field: "urlSchemes scheme")
    }
  }

  private static func validateDocumentTypeEntry(_ doc: DocumentTypeEntry) throws(PackageError) {
    try Self.validateSingleLineText(doc.name, field: "documentTypes.name")
    if let role = doc.role {
      try Self.validateSingleLineText(role, field: "documentTypes.role")
    }
    if let extensions = doc.extensions {
      for ext in extensions {
        try Self.validateSingleLineText(ext, field: "documentTypes.extensions")
      }
    }
    if let contentTypes = doc.contentTypes {
      for uti in contentTypes {
        try Self.validateSingleLineText(uti, field: "documentTypes.contentTypes")
      }
    }
    if let mimeTypes = doc.mimeTypes {
      for mime in mimeTypes {
        try Self.validateSingleLineText(mime, field: "documentTypes.mimeTypes")
      }
    }
    if let iconFile = doc.iconFile {
      try PackageOptions.validateSafeName(iconFile, field: "documentTypes.iconFile")
    }
  }

  private static func validateSingleLineText(
    _ text: String,
    field: String,
    forbiddenBytes: [UInt8] = []
  ) throws(PackageError) {
    let trimmed = text.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else {
      throw .manifestParseFailed(reason: "'\(field)' must not be empty")
    }
    for byte in text.utf8 {
      if byte < 0x20 || byte == 0x7F {
        throw .manifestParseFailed(reason: "'\(field)' must not contain control characters")
      }
      if forbiddenBytes.contains(byte) {
        throw .manifestParseFailed(
          reason: "'\(field)' contains disallowed character '\(UnicodeScalar(byte))'"
        )
      }
    }
  }

  private static func validateNonEmptyText(_ text: String, field: String) throws(PackageError) {
    let trimmed = text.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty else {
      throw .manifestParseFailed(reason: "'\(field)' must not be empty")
    }
    for byte in text.utf8 where byte == 0 || (byte < 0x20 && byte != 0x09) || byte == 0x7F {
      throw .manifestParseFailed(reason: "'\(field)' must not contain control characters")
    }
  }

  internal static func resolveRelativePath(_ path: String, baseDirectory: String) -> String {
    if Self.isAbsolutePath(path) {
      return path
    }
    return PackageFileSystem.joinPath(baseDirectory, path)
  }

  private static func isAbsolutePath(_ path: String) -> Bool {
    if path.hasPrefix("/") || path.hasPrefix("\\") {
      return true
    }
    let bytes = Array(path.utf8)
    if bytes.count >= 2 && bytes[1] == 0x3A {
      let first = bytes[0]
      return (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A)
    }
    return false
  }
}
