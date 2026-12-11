package import SerenaCore

#if os(macOS) && canImport(CSerenaMacDesktop)
  internal import CSerenaMacDesktop
#endif

/// Status returned by `MacShellBridge` generic-password Keychain operations.
package enum MacKeychainStatus: UInt8, Sendable, Equatable {
  case ok = 0
  case notFound = 1
  case invalidArgs = 2
  case authFailed = 3
  case error = 4
}

/// Raw result returned by `MacShellBridge` native open/save panel calls.
package enum MacFileDialogBridgeOutcome: Sendable, Equatable {
  case selected([String])
  case cancelled
  case failed(String)
}

/// `@safe` leaf wrapping `CSerenaMacDesktop` file dialogs, drag-out, window autosave/fullscreen,
/// workspace launch, notification bundle check, and Keychain CRUD calls.
@safe
package enum MacShellBridge {
  // MARK: - Native File Open / Save Dialogs

  package static func openFileDialog(
    title: String?,
    message: String?,
    prompt: String?,
    defaultDirectory: String?,
    allowedExtensions: [String],
    canChooseFiles: Bool,
    canChooseDirectories: Bool,
    allowsMultipleSelection: Bool
  ) -> MacFileDialogBridgeOutcome {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return runFileDialog(
        isSave: false,
        title: title,
        message: message,
        prompt: prompt,
        defaultDirectory: defaultDirectory,
        defaultFilename: nil,
        allowedExtensions: allowedExtensions,
        canChooseFiles: canChooseFiles,
        canChooseDirectories: canChooseDirectories,
        allowsMultipleSelection: allowsMultipleSelection
      )
    #else
      _ = (
        title, message, prompt, defaultDirectory, allowedExtensions,
        canChooseFiles, canChooseDirectories, allowsMultipleSelection
      )
      return .failed("macOS file dialogs are unavailable on this platform")
    #endif
  }

  package static func saveFileDialog(
    title: String?,
    message: String?,
    prompt: String?,
    defaultDirectory: String?,
    defaultFilename: String?,
    allowedExtensions: [String]
  ) -> MacFileDialogBridgeOutcome {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return runFileDialog(
        isSave: true,
        title: title,
        message: message,
        prompt: prompt,
        defaultDirectory: defaultDirectory,
        defaultFilename: defaultFilename,
        allowedExtensions: allowedExtensions,
        canChooseFiles: true,
        canChooseDirectories: false,
        allowsMultipleSelection: false
      )
    #else
      _ = (title, message, prompt, defaultDirectory, defaultFilename, allowedExtensions)
      return .failed("macOS file dialogs are unavailable on this platform")
    #endif
  }

  // MARK: - OS File & Text Drag-Out

  @discardableResult
  package static func dragOutFiles(
    _ paths: [String],
    in nsWindow: NativeSurfaceHandle,
    at position: SIMD2<Float>
  ) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !paths.isEmpty,
        !nsWindow.isNull,
        position.x.isFinite,
        position.y.isFinite,
        let rawWin = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return false
      }
      var arena = CStringArena()
      let offsets = paths.map { arena.append($0) }
      return unsafe arena.withBasePointer { base in
        var ptrs: [UnsafePointer<CChar>?] = unsafe offsets.map { offset in
          offset >= 0 ? unsafe base?.advanced(by: offset) : nil
        }
        return ptrs.withUnsafeMutableBufferPointer { buf in
          unsafe serena_mac_drag_out_files(
            rawWin, position.x, position.y, buf.baseAddress, buf.count
          ) != 0
        }
      }
    #else
      _ = (paths, nsWindow, position)
      return false
    #endif
  }

  @discardableResult
  package static func dragOutText(
    _ text: String,
    in nsWindow: NativeSurfaceHandle,
    at position: SIMD2<Float>
  ) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !text.isEmpty,
        !nsWindow.isNull,
        position.x.isFinite,
        position.y.isFinite,
        let rawWin = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return false
      }
      return text.withCString { cText in
        unsafe serena_mac_drag_out_text(rawWin, position.x, position.y, cText) != 0
      }
    #else
      _ = (text, nsWindow, position)
      return false
    #endif
  }

  // MARK: - Notification Bundle Probe

  package static var isAppBundledForNotifications: Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return serena_mac_notify_is_bundled() != 0
    #else
      return false
    #endif
  }
}

extension MacShellBridge {
  // MARK: - Window Frame Autosave, Native Fullscreen, & Workspace Launch

  @discardableResult
  package static func setWindowFrameAutosaveName(
    _ name: String,
    on nsWindow: NativeSurfaceHandle
  ) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !nsWindow.isNull,
        !name.utf8.contains(0),
        let rawWin = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return false
      }
      return name.withCString { cName in
        unsafe serena_mac_window_set_frame_autosave_name(rawWin, cName) != 0
      }
    #else
      _ = (name, nsWindow)
      return false
    #endif
  }

  @discardableResult
  package static func toggleWindowFullScreen(on nsWindow: NativeSurfaceHandle) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !nsWindow.isNull,
        let rawWin = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return false
      }
      return unsafe serena_mac_window_toggle_fullscreen(rawWin) != 0
    #else
      _ = nsWindow
      return false
    #endif
  }

  package static func isWindowFullScreen(_ nsWindow: NativeSurfaceHandle) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !nsWindow.isNull,
        let rawWin = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return false
      }
      return unsafe serena_mac_window_is_fullscreen(rawWin) != 0
    #else
      _ = nsWindow
      return false
    #endif
  }

  @discardableResult
  package static func validateWorkspaceExternalURL(_ urlString: String) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !urlString.isEmpty && !urlString.utf8.contains(0) else { return false }
      return urlString.withCString { cURL in
        unsafe serena_mac_workspace_validate_external_url(cURL) != 0
      }
    #else
      _ = urlString
      return false
    #endif
  }

  @discardableResult
  package static func workspaceOpenURL(_ urlString: String) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !urlString.isEmpty && !urlString.utf8.contains(0) else { return false }
      return urlString.withCString { cURL in
        unsafe serena_mac_workspace_open_url(cURL) != 0
      }
    #else
      _ = urlString
      return false
    #endif
  }

  @discardableResult
  package static func workspaceOpenPath(_ path: String) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !path.isEmpty && !path.utf8.contains(0) else { return false }
      return path.withCString { cPath in
        unsafe serena_mac_workspace_open_path(cPath) != 0
      }
    #else
      _ = path
      return false
    #endif
  }

  @discardableResult
  package static func workspaceRevealPath(_ path: String) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !path.isEmpty && !path.utf8.contains(0) else { return false }
      return path.withCString { cPath in
        unsafe serena_mac_workspace_reveal_path(cPath) != 0
      }
    #else
      _ = path
      return false
    #endif
  }

  // MARK: - OS Keychain CRUD

  package static func keychainSet(
    service: String,
    account: String,
    secret: [UInt8]
  ) -> MacKeychainStatus {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !service.utf8.contains(0) && !account.utf8.contains(0) else {
        return .invalidArgs
      }
      let rawStatus: UInt8 = service.withCString { cSvc in
        account.withCString { cAcct in
          secret.withUnsafeBufferPointer { buf in
            unsafe serena_mac_keychain_set(cSvc, cAcct, buf.baseAddress, buf.count)
          }
        }
      }
      return MacKeychainStatus(rawValue: rawStatus) ?? .error
    #else
      _ = (service, account, secret)
      return .error
    #endif
  }

  package static func keychainGet(
    service: String,
    account: String
  ) -> (status: MacKeychainStatus, bytes: [UInt8]?) {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !service.utf8.contains(0) && !account.utf8.contains(0) else {
        return (.invalidArgs, nil)
      }
      var outPtr: UnsafeMutablePointer<UInt8>?
      var outLen: Int = 0
      let rawStatus: UInt8 = service.withCString { cSvc in
        account.withCString { cAcct in
          unsafe serena_mac_keychain_get(cSvc, cAcct, &outPtr, &outLen)
        }
      }
      defer {
        if let ptr = unsafe outPtr {
          unsafe serena_mac_keychain_free_bytes(ptr, outLen)
        }
      }
      let status = MacKeychainStatus(rawValue: rawStatus) ?? .error
      guard status == .ok else { return (status, nil) }
      guard outLen > 0, let ptr = unsafe outPtr else { return (.ok, []) }
      let copied = unsafe Array(UnsafeBufferPointer(start: ptr, count: outLen))
      return (.ok, copied)
    #else
      _ = (service, account)
      return (.error, nil)
    #endif
  }

  package static func keychainDelete(service: String, account: String) -> MacKeychainStatus {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      guard !service.utf8.contains(0) && !account.utf8.contains(0) else {
        return .invalidArgs
      }
      let rawStatus: UInt8 = service.withCString { cSvc in
        account.withCString { cAcct in
          unsafe serena_mac_keychain_delete(cSvc, cAcct)
        }
      }
      return MacKeychainStatus(rawValue: rawStatus) ?? .error
    #else
      _ = (service, account)
      return .error
    #endif
  }

  #if os(macOS) && canImport(CSerenaMacDesktop)
    private static func runFileDialog(
      isSave: Bool,
      title: String?,
      message: String?,
      prompt: String?,
      defaultDirectory: String?,
      defaultFilename: String?,
      allowedExtensions: [String],
      canChooseFiles: Bool,
      canChooseDirectories: Bool,
      allowsMultipleSelection: Bool
    ) -> MacFileDialogBridgeOutcome {
      var arena = CStringArena()
      let titleOff = arena.append(title)
      let msgOff = arena.append(message)
      let promptOff = arena.append(prompt)
      let dirOff = arena.append(defaultDirectory)
      let nameOff = arena.append(defaultFilename)
      let extOffsets = allowedExtensions.map { arena.append($0) }
      var result = unsafe SerenaMacFileDialogResult()
      defer { unsafe serena_mac_file_dialog_free_result(&result) }
      let ok = unsafe arena.withBasePointer { base -> Bool in
        var extPtrs: [UnsafePointer<CChar>?] = unsafe extOffsets.map { off in
          off >= 0 ? unsafe base?.advanced(by: off) : nil
        }
        return extPtrs.withUnsafeMutableBufferPointer { extBuf in
          var opts = unsafe SerenaMacFileDialogOptions(
            title: titleOff >= 0 ? unsafe base?.advanced(by: titleOff) : nil,
            message: msgOff >= 0 ? unsafe base?.advanced(by: msgOff) : nil,
            prompt: promptOff >= 0 ? unsafe base?.advanced(by: promptOff) : nil,
            default_directory: dirOff >= 0 ? unsafe base?.advanced(by: dirOff) : nil,
            default_filename: nameOff >= 0 ? unsafe base?.advanced(by: nameOff) : nil,
            allowed_extensions: extBuf.count > 0 ? extBuf.baseAddress : nil,
            allowed_extension_count: extBuf.count,
            can_choose_files: canChooseFiles ? 1 : 0,
            can_choose_directories: canChooseDirectories ? 1 : 0,
            allows_multiple_selection: allowsMultipleSelection ? 1 : 0
          )
          if isSave {
            return unsafe serena_mac_file_dialog_save(&opts, &result) != 0
          }
          return unsafe serena_mac_file_dialog_open(&opts, &result) != 0
        }
      }
      if !ok {
        let errCode = unsafe result.error_code
        if Int(errCode) == SERENA_MAC_DIALOG_NOT_MAIN_THREAD {
          return .failed("macOS file dialog must execute on the main thread")
        }
        return .failed("macOS file dialog failed with error code \(errCode)")
      }
      guard unsafe result.accepted != 0 else { return .cancelled }
      return .selected(unsafe decodeNulSeparatedPaths(result))
    }

    @unsafe
    private static func decodeNulSeparatedPaths(
      _ result: SerenaMacFileDialogResult
    ) -> [String] {
      guard let base = unsafe result.paths_nul_sep, unsafe result.paths_byte_len > 0 else {
        return []
      }
      let byteLen = unsafe result.paths_byte_len
      let raw = unsafe UnsafeRawBufferPointer(start: base, count: byteLen)
      var paths: [String] = []
      paths.reserveCapacity(unsafe result.path_count)
      var start = 0
      for idx in 0..<raw.count where unsafe raw[idx] == 0 {
        if idx > start {
          let slice = unsafe raw[start..<idx]
          paths.append(unsafe String(decoding: slice, as: UTF8.self))
        }
        start = idx + 1
      }
      return paths
    }
  #endif
}

/// Flat UTF-8 NUL-terminated C-string staging arena keeping strings alive across a single FFI call
/// with zero recursive stack frames.
@safe
internal struct CStringArena {
  private var storage: [CChar] = []

  internal mutating func append(_ value: String?) -> Int {
    guard let value, !value.isEmpty, !value.utf8.contains(0) else { return -1 }
    let offset = storage.count
    storage.append(contentsOf: value.utf8CString)
    return offset
  }

  @unsafe
  internal func withBasePointer<R>(_ body: (UnsafePointer<CChar>?) -> R) -> R {
    if storage.isEmpty {
      return body(nil)
    }
    return storage.withUnsafeBufferPointer { buf in
      unsafe body(buf.baseAddress)
    }
  }
}
