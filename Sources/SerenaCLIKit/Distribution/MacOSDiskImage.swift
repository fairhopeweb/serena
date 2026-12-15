#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

/// Stages a disk image without a GUI login or Finder automation.
internal enum MacOSDiskImage {
  internal static func create(
    app: String, context: ResolvedPackageContext
  ) async throws(PackageError) {
    let options = context.options
    let stage = PackageFileSystem.makeTemporaryPath(
      in: options.outputDirectory, prefix: "dmg-stage")
    try PackageFileSystem.createDirectory(at: stage)
    defer { try? PackageFileSystem.removeItemIfExists(at: stage) }
    let image = context.artifactPath
    let name = context.displayName + ".app"
    try PackageFileSystem.copyItem(from: app, to: "\(stage)/\(name)", overwrite: false)
    try PackageFileSystem.createSymbolicLink(
      at: "\(stage)/Applications", destination: "/Applications")
    try await MacOSPackager.stageDMGVolumeIcon(appBundlePath: app, stageDir: stage)
    let args = ["create", "-volname", context.displayName, "-srcfolder", stage, "-fs", "HFS+"]
    if let layout = options.manifest?.dmgLayout, let source = layout.backgroundImage {
      let filename = PackageFileSystem.lastPathComponent(of: source)
      try PackageFileSystem.createDirectory(at: "\(stage)/.background")
      try PackageFileSystem.copyRegularFileFollowingSymlinks(
        from: source, to: "\(stage)/.background/\(filename)", overwrite: false)
      try await createWithBackground(
        arguments: args, layout: layout, filename: filename, context: context)
    } else {
      if let layout = options.manifest?.dmgLayout {
        let bytes = try FinderLayout.encode(layout: layout, application: name)
        try PackageFileSystem.writeBytes(bytes, to: "\(stage)/.DS_Store")
      }
      _ = try await PackageCommandRunner.run(
        "hdiutil", arguments: args + ["-format", "UDZO", image])
    }
    let signer = MacOSSigning(options: options)
    try await signer.sign(image, image: true)
    if options.verify {
      _ = try await PackageCommandRunner.run("hdiutil", arguments: ["verify", image])
      if options.sign != .none { try await signer.verify(image) }
    }
  }

  /// Finder's background alias refers to the final volume. Write it before compression and
  /// detach the private mount even if encoding or writing the layout fails.
  private static func createWithBackground(
    arguments: [String], layout: DMGLayout, filename: String, context: ResolvedPackageContext
  ) async throws(PackageError) {
    let temp = PackageFileSystem.makeTemporaryPath(
      in: context.options.outputDirectory, prefix: "layout")
    let disk = temp + ".dmg"
    let mount = URL(fileURLWithPath: temp).standardizedFileURL.path
    try PackageFileSystem.createDirectory(at: mount)
    var mounted = false
    defer {
      if !mounted {
        try? PackageFileSystem.removeItemIfExists(at: mount)
        try? PackageFileSystem.removeItemIfExists(at: disk)
      }
    }
    _ = try await PackageCommandRunner.run(
      "hdiutil", arguments: arguments + ["-format", "UDRW", disk])
    _ = try await PackageCommandRunner.run(
      "hdiutil", arguments: ["attach", disk, "-nobrowse", "-noautoopen", "-mountpoint", mount])
    mounted = true
    do {
      let alias = try FinderLayout.alias(
        mount: mount, volume: context.displayName, filename: filename)
      let store = try FinderLayout.encode(
        layout: layout, application: context.displayName + ".app", backgroundAlias: alias)
      try PackageFileSystem.writeBytes(store, to: "\(mount)/.DS_Store")
    } catch {
      try await detach(mount)
      mounted = false
      throw error
    }
    try await detach(mount)
    mounted = false
    _ = try await PackageCommandRunner.run(
      "hdiutil",
      arguments: ["convert", disk, "-format", "UDZO", "-o", context.artifactPath])
  }

  private static func detach(_ mount: String) async throws(PackageError) {
    // A cancelled packaging task must still wait for hdiutil to release the mounted volume.
    let result = await Task {
      do {
        _ = try await PackageCommandRunner.run("hdiutil", arguments: ["detach", mount])
        return nil as PackageError?
      } catch {
        return .verificationFailed(reason: "Detach failed at \(mount): \(error)")
      }
    }.value
    if let result { throw result }
  }
}
