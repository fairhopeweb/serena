/// Single release entry for Sparkle 2.x RSS appcast XML generation.
package struct SparkleAppcastItem: Sendable, Equatable {
  package var title: String
  package var version: String
  package var shortVersionString: String
  package var downloadURL: String
  package var edSignature: String
  package var lengthBytes: Int64
  package var minimumSystemVersion: String
  package var pubDate: String?
  package var releaseNotesHTML: String?
  package var mimeType: String

  package init(
    title: String,
    version: String,
    shortVersionString: String,
    downloadURL: String,
    edSignature: String,
    lengthBytes: Int64,
    minimumSystemVersion: String = "27.0",
    pubDate: String? = nil,
    releaseNotesHTML: String? = nil,
    mimeType: String = "application/octet-stream"
  ) {
    self.title = title
    self.version = version
    self.shortVersionString = shortVersionString
    self.downloadURL = downloadURL
    self.edSignature = edSignature
    self.lengthBytes = lengthBytes
    self.minimumSystemVersion = minimumSystemVersion
    self.pubDate = pubDate
    self.releaseNotesHTML = releaseNotesHTML
    self.mimeType = mimeType
  }
}

/// Typed representation of XML 1.0 Property List values for deterministic rendering and safe merge.
internal enum PlistValue: Sendable, Equatable {
  case string(String)
  case integer(String)
  case real(String)
  case bool(Bool)
  case date(String)
  case data(String)
  case array([PlistValue])
  case dict([String: PlistValue])
}

extension PackageArtifacts {
  /// Mandatory `Info.plist` keys preserved against override by `--info-plist` merge files.
  internal static let mandatoryInfoPlistKeys: Set<String> = [
    "CFBundleExecutable",
    "CFBundleIdentifier",
    "CFBundlePackageType",
    "CFBundleInfoDictionaryVersion",
  ]

  /// Merges top-level `<dict>` keys from `overrideXML` into `baseXML`, adding custom keys and
  /// overriding non-mandatory defaults while preserving mandatory bundle identity keys.
  package static func mergeInfoPlist(
    _ baseXML: String,
    withOverrideXML overrideXML: String
  ) throws(PackageError) -> String {
    var baseDict = try XMLPlistParser.parseRootDictionary(baseXML, field: "base Info.plist")
    let overrideDict = try XMLPlistParser.parseRootDictionary(
      overrideXML,
      field: "--info-plist"
    )
    for (key, value) in overrideDict where !Self.mandatoryInfoPlistKeys.contains(key) {
      baseDict[key] = value
    }
    return Self.renderXMLPlistDocument(.dict(baseDict))
  }

  /// Validates an entitlements XML plist and returns `true` when
  /// `com.apple.security.app-sandbox` is explicitly set to `<true/>`.
  package static func entitlementsContainAppSandbox(
    _ xmlText: String
  ) throws(PackageError) -> Bool {
    let dict = try XMLPlistParser.parseRootDictionary(xmlText, field: "entitlements")
    return dict["com.apple.security.app-sandbox"] == .bool(true)
  }

  /// Renders a `pkgbuild` component plist disabling bundle relocation for `bundleRelativePath`.
  package static func renderPKGComponentPlist(bundleRelativePath: String) -> String {
    let cleanPath = Self.stripIllegalXMLScalars(bundleRelativePath)
    let component: PlistValue = .array([
      .dict([
        "BundleHasStrictIdentifier": .bool(true),
        "BundleIsRelocatable": .bool(false),
        "BundleIsVersionChecked": .bool(true),
        "BundleOverwriteAction": .string("upgrade"),
        "RootRelativeBundlePath": .string(cleanPath),
      ])
    ])
    return Self.renderXMLPlistDocument(component)
  }

  /// Renders a deterministic, XML-escaped Sparkle 2.x RSS appcast feed.
  package static func renderSparkleAppcast(
    channelTitle: String,
    channelLink: String? = nil,
    items: [SparkleAppcastItem]
  ) -> String {
    let escTitle = Self.escapeXML(channelTitle)
    var lines: [String] = [
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
      "<rss version=\"2.0\" "
        + "xmlns:sparkle=\"http://www.andymatuschak.org/xml-namespaces/sparkle\" "
        + "xmlns:dc=\"http://purl.org/dc/elements/1.1/\">",
      "  <channel>",
      "    <title>\(escTitle)</title>",
    ]
    if let channelLink, !channelLink.isEmpty {
      lines.append("    <link>\(Self.escapeXML(channelLink))</link>")
    }
    for item in items {
      lines.append(contentsOf: Self.renderSparkleAppcastItemLines(item))
    }
    lines.append("  </channel>")
    lines.append("</rss>")
    return lines.joined(separator: "\n") + "\n"
  }

  private static func renderSparkleAppcastItemLines(_ item: SparkleAppcastItem) -> [String] {
    let safeLength = max(item.lengthBytes, 0)
    var lines: [String] = [
      "    <item>",
      "      <title>\(Self.escapeXML(item.title))</title>",
    ]
    if let pubDate = item.pubDate, !pubDate.isEmpty {
      lines.append("      <pubDate>\(Self.escapeXML(pubDate))</pubDate>")
    }
    lines.append(
      "      <sparkle:version>\(Self.escapeXML(item.version))</sparkle:version>"
    )
    lines.append(
      "      <sparkle:shortVersionString>\(Self.escapeXML(item.shortVersionString))"
        + "</sparkle:shortVersionString>"
    )
    lines.append(
      "      <sparkle:minimumSystemVersion>\(Self.escapeXML(item.minimumSystemVersion))"
        + "</sparkle:minimumSystemVersion>"
    )
    if let notes = item.releaseNotesHTML, !notes.isEmpty {
      lines.append("      <description>\(Self.escapeXML(notes))</description>")
    }
    let enc =
      "      <enclosure url=\"\(Self.escapeXML(item.downloadURL))\" "
      + "sparkle:edSignature=\"\(Self.escapeXML(item.edSignature))\" "
      + "length=\"\(safeLength)\" type=\"\(Self.escapeXML(item.mimeType))\"/>"
    lines.append(enc)
    lines.append("    </item>")
    return lines
  }

  internal static func renderXMLPlistDocument(_ root: PlistValue) -> String {
    var lines: [String] = [
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
      "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" "
        + "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">",
      "<plist version=\"1.0\">",
    ]
    Self.appendPlistValue(root, indent: "", to: &lines)
    lines.append("</plist>")
    return lines.joined(separator: "\n") + "\n"
  }

  private static func appendPlistValue(
    _ value: PlistValue,
    indent: String,
    to lines: inout [String]
  ) {
    switch value {
    case .string(let text):
      lines.append("\(indent)<string>\(Self.escapeXML(text))</string>")
    case .integer(let text):
      lines.append("\(indent)<integer>\(Self.escapeXML(text))</integer>")
    case .real(let text):
      lines.append("\(indent)<real>\(Self.escapeXML(text))</real>")
    case .bool(let flag):
      lines.append("\(indent)\(flag ? "<true/>" : "<false/>")")
    case .date(let text):
      lines.append("\(indent)<date>\(Self.escapeXML(text))</date>")
    case .data(let text):
      lines.append("\(indent)<data>\(Self.escapeXML(text))</data>")
    case .array(let items):
      if items.isEmpty {
        lines.append("\(indent)<array/>")
        return
      }
      lines.append("\(indent)<array>")
      for item in items {
        Self.appendPlistValue(item, indent: indent + "\t", to: &lines)
      }
      lines.append("\(indent)</array>")
    case .dict(let entries):
      if entries.isEmpty {
        lines.append("\(indent)<dict/>")
        return
      }
      lines.append("\(indent)<dict>")
      for key in entries.keys.sorted() {
        guard let entry = entries[key] else { continue }
        lines.append("\(indent)\t<key>\(Self.escapeXML(key))</key>")
        Self.appendPlistValue(entry, indent: indent + "\t", to: &lines)
      }
      lines.append("\(indent)</dict>")
    }
  }
}
