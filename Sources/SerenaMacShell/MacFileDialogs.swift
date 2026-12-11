#if os(macOS)
  private import AppKit
  package import SerenaHostSPI
  private import UniformTypeIdentifiers

  /// Pure-Swift macOS `NSOpenPanel` / `NSSavePanel` file dialog driver using `UTType` filtering.
  @safe
  package final class MacFileDialogDriver: FileDialogDriver, Sendable {
    package init() {}

    package func showOpenPanel(_ spec: OpenDialogSpec) async -> FileDialogResult {
      await MainActor.run {
        _ = NSApplication.shared
        let panel = NSOpenPanel()
        Self.configurePanel(
          panel,
          title: spec.title,
          message: spec.message,
          prompt: spec.prompt,
          defaultDirectory: spec.defaultDirectory,
          defaultFilename: nil,
          allowedExtensions: spec.allAllowedExtensions
        )
        let chooseFiles = spec.canChooseFiles || !spec.canChooseDirectories
        panel.canChooseFiles = chooseFiles
        panel.canChooseDirectories = spec.canChooseDirectories
        panel.allowsMultipleSelection = spec.allowsMultipleSelection
        guard panel.runModal() == .OK else { return .cancelled }
        let paths = panel.urls.map(\.path).filter { !$0.isEmpty }
        return .selected(paths)
      }
    }

    package func showSavePanel(_ spec: SaveDialogSpec) async -> FileDialogResult {
      await MainActor.run {
        _ = NSApplication.shared
        let panel = NSSavePanel()
        Self.configurePanel(
          panel,
          title: spec.title,
          message: spec.message,
          prompt: spec.prompt,
          defaultDirectory: spec.defaultDirectory,
          defaultFilename: spec.defaultFilename,
          allowedExtensions: spec.allAllowedExtensions
        )
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url, !url.path.isEmpty else {
          return .cancelled
        }
        return .selected([url.path])
      }
    }

    @MainActor
    private static func configurePanel(
      _ panel: NSSavePanel,
      title: String?,
      message: String?,
      prompt: String?,
      defaultDirectory: String?,
      defaultFilename: String?,
      allowedExtensions: [String]
    ) {
      if let title, !title.isEmpty { panel.title = title }
      if let message, !message.isEmpty { panel.message = message }
      if let prompt, !prompt.isEmpty { panel.prompt = prompt }
      if let dir = defaultDirectory, !dir.isEmpty {
        panel.directoryURL = URL(fileURLWithPath: dir, isDirectory: true)
      }
      if let filename = defaultFilename, !filename.isEmpty {
        panel.nameFieldStringValue = filename
      }
      let types = buildUTTypes(allowedExtensions)
      if !types.isEmpty {
        panel.allowedContentTypes = types
      }
    }

    private static func buildUTTypes(_ extensions: [String]) -> [UTType] {
      var types: [UTType] = []
      types.reserveCapacity(extensions.count)
      for raw in extensions {
        var ext = raw
        while ext.hasPrefix(".") { ext.removeFirst() }
        guard !ext.isEmpty else { continue }
        if let ut = UTType(filenameExtension: ext) {
          types.append(ut)
        }
      }
      return types
    }
  }
#endif
