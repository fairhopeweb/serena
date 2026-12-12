import SerenaCLIKit
import Testing

@Suite("Package property list validation and scalar fidelity")
struct PackagePropertyListTests {
  @Test("Merge preserves scalar types and spelling even for integral reals")
  func preserveScalars() throws {
    let xml = """
      <plist><dict><key>K</key><array>
      <integer>7</integer><real>7.0</real><string>$null</string>
      <data>AQI=</data><date>2025-01-01T00:00:00Z</date>
      </array></dict></plist>
      """
    let merged = try PackageArtifacts.mergeInfoPlist("<plist><dict/></plist>", withOverrideXML: xml)
    for scalar in [
      "<integer>7</integer>", "<real>7.0</real>", "<string>$null</string>",
      "<data>AQI=</data>", "<date>2025-01-01T00:00:00Z</date>",
    ] {
      #expect(merged.contains(scalar))
    }
  }

  @Test("Only a complete XML document with an explicit self-closing boolean grants sandbox")
  func strictSandbox() throws {
    let prefix = "<plist><dict><key>com.apple.security.app-sandbox</key>"
    let suffix = "</dict></plist>"
    let valid = prefix + "<true/>" + suffix
    #expect(try PackageArtifacts.entitlementsContainAppSandbox(valid))
    for invalid in [
      valid + "trailing", valid + valid, prefix + "<true></true>" + suffix,
      prefix + "<string>&#1;</string>" + suffix,
    ] {
      #expect(throws: PackageError.self) {
        try PackageArtifacts.entitlementsContainAppSandbox(invalid)
      }
    }
  }
}
