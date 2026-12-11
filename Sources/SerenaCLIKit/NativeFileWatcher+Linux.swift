internal struct ParsedInotifyRecord: Sendable, Equatable {
  let path: String
  let rootPath: String
  let kind: NativeFileWatchEventKind
}

internal struct ParsedInotifyBatch: Sendable, Equatable {
  var records: [ParsedInotifyRecord] = []
  var needsRescan: Bool = false
}

/// Pure-Swift Linux `inotify_event` binary stream parser shared by the Linux watcher loop and
/// cross-platform unit tests.
internal enum LinuxInotifyParser {
  static let headerSize: Int = 16
  static let maskModify: UInt32 = 0x0000_0002
  static let maskAttrib: UInt32 = 0x0000_0004
  static let maskCloseWrite: UInt32 = 0x0000_0008
  static let maskMovedFrom: UInt32 = 0x0000_0040
  static let maskMovedTo: UInt32 = 0x0000_0080
  static let maskCreate: UInt32 = 0x0000_0100
  static let maskDelete: UInt32 = 0x0000_0200
  static let maskDeleteSelf: UInt32 = 0x0000_0400
  static let maskMoveSelf: UInt32 = 0x0000_0800
  static let maskQOverflow: UInt32 = 0x0000_4000
  static let maskIgnored: UInt32 = 0x0000_8000
  static let maskIsDir: UInt32 = 0x4000_0000

  /// Parses `bytesRead` bytes of kernel `inotify_event` records from `buffer`, updating watch maps
  /// on `IN_IGNORED` and handling truncated trailing records and `IN_Q_OVERFLOW` safely.
  internal static func parseLinuxInotifyBuffer(
    _ buffer: [UInt8],
    bytesRead: Int,
    defaultRootPath: String,
    targetByWD: inout [Int32: WatchTarget],
    wdByPath: inout [String: Int32]
  ) -> ParsedInotifyBatch {
    let limit = min(max(bytesRead, 0), buffer.count)
    var batch = ParsedInotifyBatch()
    var offset = 0

    while offset + Self.headerSize <= limit {
      let wd = Int32(bitPattern: Self.readUInt32HostEndian(from: buffer, at: offset))
      let mask = Self.readUInt32HostEndian(from: buffer, at: offset + 4)
      let nameLen = Int(Self.readUInt32HostEndian(from: buffer, at: offset + 12))
      let nameStart = offset + Self.headerSize
      guard nameLen >= 0, nameStart <= limit, nameLen <= limit - nameStart else { break }
      offset = nameStart + nameLen

      if (mask & Self.maskQOverflow) != 0 || wd == -1 {
        batch.needsRescan = true
        batch.records.append(
          ParsedInotifyRecord(path: defaultRootPath, rootPath: defaultRootPath, kind: .rescan)
        )
        continue
      }
      if (mask & Self.maskIgnored) != 0 {
        if let removed = targetByWD.removeValue(forKey: wd), wdByPath[removed.path] == wd {
          wdByPath.removeValue(forKey: removed.path)
        }
        batch.needsRescan = true
        continue
      }
      guard let target = targetByWD[wd] else { continue }
      let name = Self.decodeCString(from: buffer, start: nameStart, length: nameLen, limit: limit)
      if let filters = target.filterFileNames, name.isEmpty || !filters.contains(name) {
        continue
      }
      if ((mask & Self.maskIsDir) != 0
        && (mask & (Self.maskCreate | Self.maskMovedTo | Self.maskDelete | Self.maskMovedFrom))
          != 0)
        || (mask & (Self.maskDeleteSelf | Self.maskMoveSelf)) != 0
      {
        batch.needsRescan = true
      }
      let fullPath = name.isEmpty ? target.path : PackageFileSystem.joinPath(target.path, name)
      batch.records.append(
        ParsedInotifyRecord(
          path: fullPath, rootPath: target.rootPath, kind: Self.mapInotifyKind(mask)
        )
      )
    }
    return batch
  }

  private static func readUInt32HostEndian(from bytes: [UInt8], at offset: Int) -> UInt32 {
    #if _endian(big)
      return (UInt32(bytes[offset]) << 24)
        | (UInt32(bytes[offset + 1]) << 16)
        | (UInt32(bytes[offset + 2]) << 8)
        | UInt32(bytes[offset + 3])
    #else
      return UInt32(bytes[offset])
        | (UInt32(bytes[offset + 1]) << 8)
        | (UInt32(bytes[offset + 2]) << 16)
        | (UInt32(bytes[offset + 3]) << 24)
    #endif
  }

  private static func decodeCString(
    from bytes: [UInt8],
    start: Int,
    length: Int,
    limit: Int
  ) -> String {
    guard length > 0, start < limit else { return "" }
    let end = min(start + length, limit)
    var sliceEnd = start
    while sliceEnd < end && bytes[sliceEnd] != 0 { sliceEnd += 1 }
    return String(decoding: bytes[start..<sliceEnd], as: UTF8.self)
  }

  private static func mapInotifyKind(_ mask: UInt32) -> NativeFileWatchEventKind {
    if (mask & Self.maskQOverflow) != 0 { return .rescan }
    if (mask & Self.maskCreate) != 0 { return .created }
    if (mask & Self.maskDelete) != 0 { return .deleted }
    if (mask & (Self.maskMovedFrom | Self.maskMovedTo)) != 0 { return .renamed }
    if (mask & (Self.maskModify | Self.maskCloseWrite)) != 0 { return .modified }
    return .attributeChanged
  }
}

#if os(Linux)
  private import Synchronization

  #if canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
    #if canImport(sys_inotify)
      private import sys_inotify
    #endif
  #endif

  extension WatcherCore {
    private static var inotifyMask: UInt32 {
      UInt32(
        IN_MODIFY | IN_CLOSE_WRITE | IN_CREATE | IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO | IN_ATTRIB
      )
    }

    func setupLinux() {
      guard makePOSIXWakePipe() else {
        enablePollingFallback()
        return
      }
      let fd = inotify_init1(Int32(IN_NONBLOCK | IN_CLOEXEC))
      guard fd >= 0 else {
        enablePollingFallback()
        return
      }
      inotifyFD = fd
      control.withLock { $0.backend = .inotify }
      syncLinuxWatches()
    }

    func fallbackFromLinux() {
      closeLinuxWatches()
      if inotifyFD >= 0 {
        _ = close(inotifyFD)
        inotifyFD = -1
      }
      enablePollingFallback()
    }

    func syncLinuxWatches() {
      let (targets, exceeded) = enumerateTargets(includeFiles: false)
      if exceeded {
        fallbackFromLinux()
        return
      }
      let nextPaths = Set(targets.map(\.path))
      for (path, wd) in wdByPath where !nextPaths.contains(path) {
        if inotifyFD >= 0 { _ = inotify_rm_watch(inotifyFD, wd) }
        wdByPath.removeValue(forKey: path)
        targetByWD.removeValue(forKey: wd)
      }
      for target in targets where wdByPath[target.path] == nil {
        let wd = target.path.withCString { cPath in
          unsafe inotify_add_watch(inotifyFD, cPath, Self.inotifyMask)
        }
        guard wd >= 0 else {
          if errno == ENOSPC || errno == EMFILE || errno == ENFILE {
            fallbackFromLinux()
            return
          }
          continue
        }
        wdByPath[target.path] = wd
        targetByWD[wd] = target
      }
      let count = wdByPath.count
      control.withLock { $0.watchedCount = count }
    }

    func closeLinuxWatches() {
      if inotifyFD >= 0 {
        for wd in targetByWD.keys { _ = inotify_rm_watch(inotifyFD, wd) }
      }
      targetByWD.removeAll(keepingCapacity: false)
      wdByPath.removeAll(keepingCapacity: false)
      control.withLock { $0.watchedCount = 0 }
    }

    func runLinuxLoop() {
      let clock = ContinuousClock()
      var pending = PendingWatchBatch()
      var buffer = [UInt8](repeating: 0, count: 4_096)
      while !isStopped {
        if isPollingFallbackActive || inotifyFD < 0 {
          waitPOSIXFallback(timeoutMs: Int32(fallbackPollIntervalMs))
          if !isStopped { pollFallbackAndEmitIfChanged() }
          continue
        }
        let timeoutMs: Int32 = pending.remainingMilliseconds(clock: clock) ?? -1
        var pfds = [
          pollfd(fd: inotifyFD, events: Int16(POLLIN), revents: 0),
          pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0),
        ]
        let rc = pfds.withUnsafeMutableBufferPointer { buf in
          unsafe poll(buf.baseAddress, nfds_t(buf.count), timeoutMs)
        }
        if isStopped { break }
        if rc < 0 {
          if errno != EINTR { fallbackFromLinux() }
          continue
        }
        let errMask = Int16(POLLERR | POLLNVAL)
        if rc > 0 && ((pfds[0].revents & errMask) != 0 || (pfds[1].revents & errMask) != 0) {
          fallbackFromLinux()
          continue
        }
        if rc > 0 {
          if (pfds[1].revents & Int16(POLLIN)) != 0 { drainWakePipe() }
          if (pfds[0].revents & Int16(POLLIN)) != 0 {
            drainLinuxInotify(buffer: &buffer, pending: &pending, clock: clock)
          }
        }
        if let rem = pending.remainingMilliseconds(clock: clock), rem == 0,
          let event = pending.takeEvent(usedPollingFallback: false)
        {
          continuation.yield(event)
        }
      }
    }

    private func drainLinuxInotify(
      buffer: inout [UInt8],
      pending: inout PendingWatchBatch,
      clock: ContinuousClock
    ) {
      var needsRescan = false
      let defaultRoot = roots.first ?? "."
      while !isStopped && inotifyFD >= 0 {
        let n = buffer.withUnsafeMutableBytes { raw -> Int in
          guard let base = raw.baseAddress else { return -1 }
          return unsafe read(inotifyFD, base, raw.count)
        }
        if n < 0 {
          let err = errno
          if err == EINTR { continue }
          if err == EAGAIN || err == EWOULDBLOCK { break }
          fallbackFromLinux()
          return
        }
        guard n > 0 else { break }
        let parsed = LinuxInotifyParser.parseLinuxInotifyBuffer(
          buffer,
          bytesRead: n,
          defaultRootPath: defaultRoot,
          targetByWD: &targetByWD,
          wdByPath: &wdByPath
        )
        if parsed.needsRescan { needsRescan = true }
        for rec in parsed.records {
          pending.record(
            path: rec.path, rootPath: rec.rootPath, kind: rec.kind,
            debounceMs: debounceMs, clock: clock
          )
        }
      }
      if needsRescan && !isStopped && !isPollingFallbackActive { syncLinuxWatches() }
    }
  }
#endif
