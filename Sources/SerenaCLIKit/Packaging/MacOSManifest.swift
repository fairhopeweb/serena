internal import SerenaInspector

/// Asset file or tree with a destination relative to Contents/Resources.
package struct StagedResource: Codable, Equatable, Sendable {
  package var source: String
  package var destination: String
}

/// Mach-O executable with an explicit signing policy.
package struct HelperBinary: Codable, Equatable, Sendable {
  package enum Signing: Equatable, Sendable {
    case signWithEntitlements(String)
    case preserveUpstreamSignature(expectedTeamID: String)
  }

  package var source: String
  package var destination: String
  package var signing: Signing

  private enum CodingKeys: String, CodingKey {
    case source, destination, entitlements, preserveUpstreamSignature
  }

  private struct Upstream: Codable {
    var expectedTeamID: String
  }

  package init(source: String, destination: String, signing: Signing) {
    self.source = source
    self.destination = destination
    self.signing = signing
  }

  package init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    source = try values.decode(String.self, forKey: .source)
    destination = try values.decode(String.self, forKey: .destination)
    guard values.contains(.entitlements) != values.contains(.preserveUpstreamSignature) else {
      throw PackageError.manifestParseFailed(
        reason: "Specify exactly one of entitlements and preserveUpstreamSignature for each helper"
      )
    }
    if values.contains(.entitlements) {
      signing = .signWithEntitlements(try values.decode(String.self, forKey: .entitlements))
    } else {
      let upstream = try values.decode(Upstream.self, forKey: .preserveUpstreamSignature)
      signing = .preserveUpstreamSignature(expectedTeamID: upstream.expectedTeamID)
    }
  }

  package func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(source, forKey: .source)
    try values.encode(destination, forKey: .destination)
    switch signing {
    case .signWithEntitlements(let path):
      try values.encode(path, forKey: .entitlements)
    case .preserveUpstreamSignature(let team):
      try values.encode(Upstream(expectedTeamID: team), forKey: .preserveUpstreamSignature)
    }
  }
}

/// Finder geometry in points. Bounds are [x, y, width, height], centers are [x, y].
package struct DMGLayout: Codable, Equatable, Sendable {
  package var backgroundImage: String?
  package var windowBounds: [Int]
  package var applicationPosition: [Int]
  package var applicationsPosition: [Int]
  package var iconSize: Int

  internal func validate() throws(PackageError) {
    if let backgroundImage {
      try PackageOptions.validateFilePath(backgroundImage, field: "dmgLayout.backgroundImage")
    }
    guard windowBounds.count == 4, windowBounds.allSatisfy({ Int16(exactly: $0) != nil }),
      windowBounds[2] > 0, windowBounds[3] > 0, (16...512).contains(iconSize)
    else { throw .manifestParseFailed(reason: "Invalid dmgLayout window bounds or icon size") }
    for position in [applicationPosition, applicationsPosition] {
      guard position.count == 2, (0..<windowBounds[2]).contains(position[0]),
        (0..<windowBounds[3]).contains(position[1])
      else { throw .manifestParseFailed(reason: "Invalid dmgLayout icon position") }
    }
  }
}

extension SerenaAppManifest {
  internal static func validateArtifactKeys(_ object: [String: JSONValue]) throws(PackageError) {
    if let resources = object["stagedResources"], !resources.isNull {
      try validateObjectArrayKeys(
        resources, field: "stagedResources",
        allowedKeys: [
          "source", "destination",
        ])
    }
    if let helpers = object["helperBinaries"], !helpers.isNull {
      try validateObjectArrayKeys(
        helpers, field: "helperBinaries",
        allowedKeys: [
          "source", "destination", "entitlements", "preserveUpstreamSignature",
        ])
      for helper in helpers.arrayValue ?? [] {
        if let policy = helper["preserveUpstreamSignature"]?.objectValue,
          policy.keys.contains(where: { $0 != "expectedTeamID" })
        {
          throw .manifestParseFailed(reason: "Unknown preserveUpstreamSignature key")
        }
      }
    }
    if let layout = object["dmgLayout"]?.objectValue {
      let allowed = [
        "backgroundImage", "windowBounds", "applicationPosition", "applicationsPosition",
        "iconSize",
      ]
      for key in layout.keys where !allowed.contains(key) {
        throw .manifestParseFailed(reason: "Unknown key 'dmgLayout.\(key)' in serena.json")
      }
    }
  }

  internal func validateMacOSArtifacts() throws(PackageError) {
    var frameworks: Set<String> = []
    for path in embeddedFrameworks ?? [] {
      try PackageOptions.validateFilePath(path, field: "embeddedFrameworks")
      let name = PackageFileSystem.lastPathComponent(of: path)
      try PackageOptions.validateSafeName(name, field: "framework name")
      guard name.hasSuffix(".framework"), frameworks.insert(name.lowercased()).inserted else {
        throw .manifestParseFailed(reason: "Expected unique .framework names, got '\(name)'")
      }
    }
    var paths: [String] = []
    for entry in stagedResources ?? [] {
      try Self.validateResource(entry.source, entry.destination, paths: &paths)
    }
    for helper in helperBinaries ?? [] {
      try Self.validateResource(helper.source, helper.destination, paths: &paths)
      switch helper.signing {
      case .signWithEntitlements(let path):
        try PackageOptions.validateFilePath(path, field: "helper entitlements")
      case .preserveUpstreamSignature(let team):
        guard team.utf8.count == 10,
          team.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) })
        else { throw .manifestParseFailed(reason: "Invalid helper expectedTeamID") }
      }
    }
    try dmgLayout?.validate()
    if let infoPlistEntries {
      try Self.validatePlist(.object(infoPlistEntries))
    }
  }

  private static func validateResource(
    _ source: String, _ destination: String, paths: inout [String]
  ) throws(PackageError) {
    try PackageOptions.validateFilePath(source, field: "resource source")
    try PackageOptions.validateFilePath(destination, field: "resource destination")
    let parts = destination.split(separator: "/", omittingEmptySubsequences: false)
    let key = destination.lowercased() + "/"
    guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
      !destination.contains("\\"), !destination.contains(":"),
      !paths.contains(where: { $0.hasPrefix(key) || key.hasPrefix($0) })
    else {
      throw .invalidPath(
        field: "resource destination", path: destination, reason: "unsafe or overlapping path"
      )
    }
    paths.append(key)
  }

  private static func validatePlist(_ value: JSONValue) throws(PackageError) {
    switch value {
    case .null:
      throw .manifestParseFailed(reason: "Plists cannot contain null")
    case .double(let value) where !value.isFinite:
      throw .manifestParseFailed(reason: "Non-finite plist number")
    case .array(let items):
      for item in items { try validatePlist(item) }
    case .object(let entries):
      for (key, value) in entries {
        try validateSingleLineText(key, field: "infoPlistEntries key")
        try validatePlist(value)
      }
    default: break
    }
  }

  internal mutating func resolveArtifactPaths(baseDirectory: String) {
    func resolve(_ source: String) -> String {
      Self.resolveRelativePath(source, baseDirectory: baseDirectory)
    }
    embeddedFrameworks = embeddedFrameworks?.map(resolve)
    stagedResources = stagedResources?.map {
      StagedResource(source: resolve($0.source), destination: $0.destination)
    }
    helperBinaries = helperBinaries?.map { entry in
      var resolved = entry
      resolved.source = resolve(entry.source)
      if case .signWithEntitlements(let path) = entry.signing {
        resolved.signing = .signWithEntitlements(resolve(path))
      }
      return resolved
    }
    if let background = dmgLayout?.backgroundImage {
      dmgLayout?.backgroundImage = resolve(background)
    }
  }

  internal var artifactInputs: [String] {
    var paths = embeddedFrameworks ?? []
    paths += stagedResources?.map(\.source) ?? []
    for helper in helperBinaries ?? [] {
      paths.append(helper.source)
      if case .signWithEntitlements(let path) = helper.signing {
        paths.append(path)
      }
    }
    if let image = dmgLayout?.backgroundImage { paths.append(image) }
    return paths
  }
}

extension PlistValue {
  internal init?(manifestValue: JSONValue) {
    switch manifestValue {
    case .null: return nil
    case .string(let value): self = .string(value)
    case .bool(let value): self = .bool(value)
    case .int(let value): self = .integer(String(value))
    case .double(let value): self = .real(String(value))
    case .array(let values): self = .array(values.compactMap(Self.init(manifestValue:)))
    case .object(let values): self = .dict(values.compactMapValues(Self.init(manifestValue:)))
    }
  }
}
