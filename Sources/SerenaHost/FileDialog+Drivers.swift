private import SerenaCore
private import Subprocess

#if os(Windows)
  internal import WinSDK
#endif

/// macOS `NSOpenPanel` / `NSSavePanel` driver executing on `MainActor` via `MacShellBridge`.
public final class MacFileDialogDriver: FileDialogDriver, Sendable {
  public init() {}

  public func showOpenPanel(_ spec: OpenDialogSpec) async -> FileDialogResult {
    let outcome = await MainActor.run {
      MacShellBridge.openFileDialog(
        title: spec.title,
        message: spec.message,
        prompt: spec.prompt,
        defaultDirectory: spec.defaultDirectory,
        allowedExtensions: spec.allAllowedExtensions,
        canChooseFiles: spec.canChooseFiles,
        canChooseDirectories: spec.canChooseDirectories,
        allowsMultipleSelection: spec.allowsMultipleSelection
      )
    }
    return Self.mapOutcome(outcome)
  }

  public func showSavePanel(_ spec: SaveDialogSpec) async -> FileDialogResult {
    let outcome = await MainActor.run {
      MacShellBridge.saveFileDialog(
        title: spec.title,
        message: spec.message,
        prompt: spec.prompt,
        defaultDirectory: spec.defaultDirectory,
        defaultFilename: spec.defaultFilename,
        allowedExtensions: spec.allAllowedExtensions
      )
    }
    return Self.mapOutcome(outcome)
  }

  private static func mapOutcome(_ outcome: MacFileDialogBridgeOutcome) -> FileDialogResult {
    switch outcome {
    case .selected(let paths): return .selected(paths)
    case .cancelled: return .cancelled
    case .failed(let detail): return .unavailable(detail)
    }
  }
}

/// Linux desktop file dialog driver using `Subprocess` to invoke `zenity` or `kdialog` directly
/// with argv arrays (zero shell invocation / zero shell injection).
public final class LinuxFileDialogDriver: FileDialogDriver, Sendable {
  public static let maxOutputBytes: Int = 1_048_576
  public static let zenityPathSeparator: String = "\u{1F}"

  public init() {}

  public func showOpenPanel(_ spec: OpenDialogSpec) async -> FileDialogResult {
    if await Self.isToolAvailable("zenity") {
      let args = Self.buildZenityOpenArguments(spec)
      return await Self.runTool("zenity", arguments: args, separator: Self.zenityPathSeparator)
    }
    if await Self.isToolAvailable("kdialog") {
      let args = Self.buildKDialogOpenArguments(spec)
      return await Self.runTool("kdialog", arguments: args, separator: "\n")
    }
    return .unavailable("Neither zenity nor kdialog is installed on PATH")
  }

  public func showSavePanel(_ spec: SaveDialogSpec) async -> FileDialogResult {
    if await Self.isToolAvailable("zenity") {
      let args = Self.buildZenitySaveArguments(spec)
      return await Self.runTool("zenity", arguments: args, separator: "\n")
    }
    if await Self.isToolAvailable("kdialog") {
      let args = Self.buildKDialogSaveArguments(spec)
      return await Self.runTool("kdialog", arguments: args, separator: "\n")
    }
    return .unavailable("Neither zenity nor kdialog is installed on PATH")
  }

  /// Builds argv arguments for `zenity --file-selection` open dialogs without shell expansion.
  public static func buildZenityOpenArguments(_ spec: OpenDialogSpec) -> [String] {
    var args = ["--file-selection"]
    if let title = sanitizeCLIArg(spec.title) {
      args.append("--title=\(title)")
    }
    if spec.canChooseDirectories && !spec.canChooseFiles {
      args.append("--directory")
    }
    if spec.allowsMultipleSelection {
      args.append("--multiple")
      args.append("--separator=\(zenityPathSeparator)")
    }
    if let dir = sanitizePath(spec.defaultDirectory) {
      let withSlash = dir.hasSuffix("/") ? dir : dir + "/"
      args.append("--filename=\(withSlash)")
    }
    appendZenityFilters(spec.filters, to: &args)
    return args
  }

  /// Builds argv arguments for `zenity --file-selection --save` dialogs.
  public static func buildZenitySaveArguments(_ spec: SaveDialogSpec) -> [String] {
    var args = ["--file-selection", "--save", "--confirm-overwrite"]
    if let title = sanitizeCLIArg(spec.title) {
      args.append("--title=\(title)")
    }
    if let initial = composeDefaultPath(
      directory: spec.defaultDirectory, filename: spec.defaultFilename
    ) {
      args.append("--filename=\(initial)")
    }
    appendZenityFilters(spec.filters, to: &args)
    return args
  }

  /// Builds argv arguments for `kdialog` open dialogs with `--` option termination.
  public static func buildKDialogOpenArguments(_ spec: OpenDialogSpec) -> [String] {
    var args: [String] = []
    if let title = sanitizeCLIArg(spec.title) {
      args.append("--title")
      args.append(title)
    }
    if spec.canChooseDirectories && !spec.canChooseFiles {
      args.append("--getexistingdirectory")
    } else {
      args.append("--getopenfilename")
      if spec.allowsMultipleSelection {
        args.append("--multiple")
        args.append("--separate-output")
      }
    }
    args.append("--")
    args.append(sanitizePath(spec.defaultDirectory) ?? ".")
    if spec.canChooseFiles {
      let filterSpec = buildKDialogFilter(spec.filters)
      if !filterSpec.isEmpty { args.append(filterSpec) }
    }
    return args
  }

  /// Builds argv arguments for `kdialog --getsavefilename` dialogs with `--` option termination.
  public static func buildKDialogSaveArguments(_ spec: SaveDialogSpec) -> [String] {
    var args: [String] = []
    if let title = sanitizeCLIArg(spec.title) {
      args.append("--title")
      args.append(title)
    }
    args.append("--getsavefilename")
    args.append("--")
    args.append(
      composeDefaultPath(directory: spec.defaultDirectory, filename: spec.defaultFilename) ?? "."
    )
    let filterSpec = buildKDialogFilter(spec.filters)
    if !filterSpec.isEmpty { args.append(filterSpec) }
    return args
  }

  /// Parses stdout emitted by `zenity` or `kdialog` into selected path strings.
  public static func parseSelectedPaths(_ stdout: String, separator: String) -> [String] {
    var trimmed = stdout
    while trimmed.last == "\n" || trimmed.last == "\r" {
      trimmed.removeLast()
    }
    guard !trimmed.isEmpty else { return [] }
    let sepChar = separator.first ?? "\n"
    return trimmed.split(separator: sepChar, omittingEmptySubsequences: true).map(String.init)
  }

  private static func appendZenityFilters(_ filters: [FileDialogFilter], to args: inout [String]) {
    for filter in filters where !filter.extensions.isEmpty {
      let globs = filter.extensions.map { "*.\($0)" }.joined(separator: " ")
      let safeName = String(filter.name.filter { $0 != "|" }).trimmingASCIIWhitespace()
      let label = safeName.isEmpty ? globs : safeName
      args.append("--file-filter=\(label) | \(globs)")
    }
  }

  private static func buildKDialogFilter(_ filters: [FileDialogFilter]) -> String {
    let clauses: [String] = filters.compactMap { filter in
      guard !filter.extensions.isEmpty else { return nil }
      let globs = filter.extensions.map { "*.\($0)" }.joined(separator: " ")
      let label = filter.name.isEmpty ? "Files" : filter.name
      return "\(label) (\(globs))"
    }
    return clauses.joined(separator: "\n")
  }

  private static func sanitizeCLIArg(_ value: String?) -> String? {
    guard let value else { return nil }
    let cleaned = value.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
    let str = String(String.UnicodeScalarView(cleaned)).trimmingASCIIWhitespace()
    return str.isEmpty ? nil : str
  }

  private static func sanitizePath(_ value: String?) -> String? {
    guard let value, !value.isEmpty, !value.utf8.contains(0) else { return nil }
    return value
  }

  private static func composeDefaultPath(directory: String?, filename: String?) -> String? {
    let cleanDir = sanitizePath(directory)
    let cleanName = sanitizeCLIArg(filename).flatMap { name in
      (!name.contains("/") && !name.contains("\\")) ? name : nil
    }
    switch (cleanDir, cleanName) {
    case (let dir?, let name?):
      return dir.hasSuffix("/") ? (dir + name) : "\(dir)/\(name)"
    case (let dir?, nil):
      return dir.hasSuffix("/") ? dir : (dir + "/")
    case (nil, let name?):
      return name
    case (nil, nil):
      return nil
    }
  }

  private static func isToolAvailable(_ name: String) async -> Bool {
    (try? await Executable.name(name).resolveExecutablePath(in: .inherit)) != nil
  }

  private static func runTool(
    _ tool: String,
    arguments: [String],
    separator: String
  ) async -> FileDialogResult {
    do {
      let result = try await Subprocess.run(
        Executable.name(tool),
        arguments: Arguments(arguments),
        output: .string(limit: maxOutputBytes),
        error: .string(limit: 65_536)
      )
      guard result.terminationStatus.isSuccess else { return .cancelled }
      let paths = parseSelectedPaths(result.standardOutput, separator: separator)
      return paths.isEmpty ? .cancelled : .selected(paths)
    } catch {
      return .unavailable("Failed to launch \(tool): \(error)")
    }
  }
}

/// Windows native `GetOpenFileNameW` / `GetSaveFileNameW` driver.
@safe
public final class Win32FileDialogDriver: FileDialogDriver, Sendable {
  public init() {}

  /// Builds a double-NUL-terminated UTF-16 filter sequence for `OPENFILENAMEW.lpstrFilter`.
  public static func buildWin32FilterUTF16(_ filters: [FileDialogFilter]) -> [UInt16] {
    var units: [UInt16] = []
    for filter in filters where !filter.extensions.isEmpty {
      let pattern = filter.extensions.map { "*.\($0)" }.joined(separator: ";")
      let label = filter.name.isEmpty ? pattern : "\(filter.name) (\(pattern))"
      units.append(contentsOf: label.utf16)
      units.append(0)
      units.append(contentsOf: pattern.utf16)
      units.append(0)
    }
    if units.isEmpty {
      units.append(contentsOf: "All Files (*.*)".utf16)
      units.append(0)
      units.append(contentsOf: "*.*".utf16)
      units.append(0)
    }
    units.append(0)
    return units
  }

  public func showOpenPanel(_ spec: OpenDialogSpec) async -> FileDialogResult {
    #if os(Windows)
      return Self.runWin32Dialog(
        isSave: false,
        title: spec.title,
        defaultDirectory: spec.defaultDirectory,
        defaultFilename: nil,
        filters: spec.filters,
        allowMulti: spec.allowsMultipleSelection
      )
    #else
      _ = spec
      return .unavailable("Win32 file dialogs are unavailable on this platform")
    #endif
  }

  public func showSavePanel(_ spec: SaveDialogSpec) async -> FileDialogResult {
    #if os(Windows)
      return Self.runWin32Dialog(
        isSave: true,
        title: spec.title,
        defaultDirectory: spec.defaultDirectory,
        defaultFilename: spec.defaultFilename,
        filters: spec.filters,
        allowMulti: false
      )
    #else
      _ = spec
      return .unavailable("Win32 file dialogs are unavailable on this platform")
    #endif
  }

  /// Decodes a NUL-separated `OPENFILENAMEW.lpstrFile` UTF-16 buffer into path strings.
  package static func decodeWin32Paths(_ buffer: [UInt16], allowMulti: Bool) -> [String] {
    guard let firstNul = buffer.firstIndex(of: 0), firstNul > 0 else { return [] }
    let first = String(decoding: buffer[0..<firstNul], as: UTF16.self)
    guard allowMulti else { return [first] }
    var idx = firstNul + 1
    var items: [String] = []
    let prefix = first.hasSuffix("\\") ? first : "\(first)\\"
    while idx < buffer.count && buffer[idx] != 0 {
      let nextNul = buffer[idx...].firstIndex(of: 0) ?? buffer.count
      let entry = String(decoding: buffer[idx..<nextNul], as: UTF16.self)
      items.append("\(prefix)\(entry)")
      idx = nextNul + 1
    }
    return items.isEmpty ? [first] : items
  }

  #if os(Windows)
    private static func runWin32Dialog(
      isSave: Bool,
      title: String?,
      defaultDirectory: String?,
      defaultFilename: String?,
      filters: [FileDialogFilter],
      allowMulti: Bool
    ) -> FileDialogResult {
      var fileBuffer = [WCHAR](repeating: 0, count: 32_768)
      if let name = defaultFilename, !name.isEmpty {
        let units = Array(name.utf16.prefix(fileBuffer.count - 1))
        for i in 0..<units.count { fileBuffer[i] = units[i] }
      }
      let filterUnits = buildWin32FilterUTF16(filters)
      let titleUnits: [WCHAR]? = title.map { Array($0.utf16) + [0] }
      let dirUnits: [WCHAR]? = defaultDirectory.map { Array($0.utf16) + [0] }
      let accepted = invokeOpenFileName(
        isSave: isSave,
        allowMulti: allowMulti,
        fileBuffer: &fileBuffer,
        filterUnits: filterUnits,
        titleUnits: titleUnits,
        dirUnits: dirUnits
      )
      guard accepted else { return .cancelled }
      let paths = decodeWin32Paths(fileBuffer, allowMulti: allowMulti && !isSave)
      return paths.isEmpty ? .cancelled : .selected(paths)
    }

    private static func invokeOpenFileName(
      isSave: Bool,
      allowMulti: Bool,
      fileBuffer: inout [WCHAR],
      filterUnits: [UInt16],
      titleUnits: [WCHAR]?,
      dirUnits: [WCHAR]?
    ) -> Bool {
      fileBuffer.withUnsafeMutableBufferPointer { fileBuf in
        filterUnits.withUnsafeBufferPointer { filterBuf in
          var ofn = unsafe OPENFILENAMEW()
          unsafe ofn.lStructSize = DWORD(unsafe MemoryLayout<OPENFILENAMEW>.size)
          unsafe ofn.lpstrFilter = filterBuf.baseAddress
          unsafe ofn.lpstrFile = fileBuf.baseAddress
          unsafe ofn.nMaxFile = DWORD(fileBuf.count)
          unsafe ofn.Flags = DWORD(OFN_EXPLORER | OFN_NOCHANGEDIR)
          if isSave {
            unsafe ofn.Flags |= DWORD(OFN_OVERWRITEPROMPT)
          } else {
            unsafe ofn.Flags |= DWORD(OFN_FILEMUSTEXIST)
            if allowMulti { unsafe ofn.Flags |= DWORD(OFN_ALLOWMULTISELECT) }
          }
          let run: () -> Bool = {
            isSave ? unsafe GetSaveFileNameW(&ofn) : unsafe GetOpenFileNameW(&ofn)
          }
          return unsafe withOptionalUTF16(titleUnits) { tPtr in
            unsafe ofn.lpstrTitle = tPtr
            return unsafe withOptionalUTF16(dirUnits) { dPtr in
              unsafe ofn.lpstrInitialDir = dPtr
              return run()
            }
          }
        }
      }
    }

    @unsafe
    private static func withOptionalUTF16<R>(
      _ units: [WCHAR]?,
      _ body: (UnsafePointer<WCHAR>?) -> R
    ) -> R {
      guard let units else { return body(nil) }
      return units.withUnsafeBufferPointer { buf in unsafe body(buf.baseAddress) }
    }
  #endif
}
