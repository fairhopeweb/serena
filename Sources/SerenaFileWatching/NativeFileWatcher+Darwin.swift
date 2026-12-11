#if canImport(Darwin)
  private import Darwin
  private import SerenaCore
  private import SerenaTesting
  private import Synchronization

  extension WatcherCore {
    private typealias DarwinKEvent = Darwin.kevent

    private static var vnodeFlags: UInt32 {
      UInt32(NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB | NOTE_RENAME | NOTE_DELETE | NOTE_LINK)
    }

    func setupDarwin() {
      guard makePOSIXWakePipe() else {
        enablePollingFallback()
        return
      }
      let kq = kqueue()
      guard kq >= 0 else {
        enablePollingFallback()
        return
      }
      _ = fcntl(kq, F_SETFD, FD_CLOEXEC)
      kqFD = kq
      var wakeEv = unsafe kevent(
        ident: UInt(wakeReadFD), filter: Int16(EVFILT_READ),
        flags: UInt16(EV_ADD | EV_CLEAR), fflags: 0, data: 0, udata: nil
      )
      guard unsafe registerKevent(&wakeEv) else {
        enablePollingFallback()
        return
      }
      let effects = control.withLock { $0.step(.backendReady(.kqueue)) }
      if case .one(.activateBackend(.kqueue)) = effects {
        _ = syncDarwinWatches(initial: true)
      }
    }

    @discardableResult
    func syncDarwinWatches(initial: Bool) -> [WatchTarget] {
      let (targets, exceeded) = enumerateTargets(includeFiles: true)
      if exceeded {
        enablePollingFallback()
        return []
      }
      let nextPaths = Set(targets.map(\.path))
      for path in fdByPath.keys where !nextPaths.contains(path) {
        removeDarwinWatch(at: path)
      }
      var added: [WatchTarget] = []
      for target in targets {
        if let names = target.filterFileNames {
          for name in names {
            let filePath = target.logicalFilePaths[name] ?? WatchPath.joinPath(target.path, name)
            if filteredFileStats[filePath] == nil, let st = POSIXFileIO.fileStat(at: filePath) {
              filteredFileStats[filePath] = st
            }
          }
        }
        if let fd = fdByPath[target.path] {
          pathByFD[fd] = target
          continue
        }
        let fd = target.path.withCString { cPath in unsafe open(cPath, O_EVTONLY | O_CLOEXEC) }
        guard fd >= 0 else {
          if errno == EMFILE || errno == ENFILE {
            enablePollingFallback()
            return []
          }
          continue
        }
        var ev = unsafe kevent(
          ident: UInt(fd), filter: Int16(EVFILT_VNODE),
          flags: UInt16(EV_ADD | EV_CLEAR), fflags: Self.vnodeFlags, data: 0, udata: nil
        )
        guard unsafe registerKevent(&ev) else {
          _ = close(fd)
          continue
        }
        fdByPath[target.path] = fd
        pathByFD[fd] = target
        if !initial { added.append(target) }
      }
      let count = fdByPath.count
      control.withLock { $0.watchedCount = count }
      return added
    }

    private func removeDarwinWatch(at path: String) {
      guard let fd = fdByPath.removeValue(forKey: path) else { return }
      pathByFD.removeValue(forKey: fd)
      _ = close(fd)
    }

    func closeDarwinWatches() {
      for fd in pathByFD.keys { _ = close(fd) }
      pathByFD.removeAll(keepingCapacity: false)
      fdByPath.removeAll(keepingCapacity: false)
      filteredFileStats.removeAll(keepingCapacity: false)
      control.withLock { $0.watchedCount = 0 }
    }

    func runDarwinLoop() {
      while let active = activeBackend {
        if active == .polling {
          waitAndPoll()
          continue
        }
        let result = waitKqueue(timeoutMs: debounceTimeoutMs)
        if isStopped { break }
        if result.fatalError {
          enablePollingFallback()
          continue
        }
        if !result.events.isEmpty {
          handleDarwinEvents(result.events)
        }
        flushIfDue()
      }
    }

    @unsafe
    private func registerKevent(_ ev: inout DarwinKEvent) -> Bool {
      guard kqFD >= 0 else { return false }
      while true {
        let rc = unsafe kevent(kqFD, &ev, 1, nil, 0, nil)
        if rc >= 0 { return true }
        if errno == EINTR { continue }
        return false
      }
    }

    private func waitKqueue(
      timeoutMs: Int32?
    ) -> (events: [(fd: Int32, fflags: UInt32)], fatalError: Bool) {
      guard kqFD >= 0 else { return ([], true) }
      var rawEvents = unsafe [DarwinKEvent](repeating: DarwinKEvent(), count: 32)
      let count: Int32 = rawEvents.withUnsafeMutableBufferPointer { buf in
        if let ms = timeoutMs {
          var ts = timespec(tv_sec: Int(ms / 1_000), tv_nsec: Int((ms % 1_000) * 1_000_000))
          return unsafe kevent(kqFD, nil, 0, buf.baseAddress, Int32(buf.count), &ts)
        }
        return unsafe kevent(kqFD, nil, 0, buf.baseAddress, Int32(buf.count), nil)
      }
      if count < 0 {
        return ([], errno != EINTR)
      }
      guard count > 0 else { return ([], false) }
      var out: [(fd: Int32, fflags: UInt32)] = []
      out.reserveCapacity(Int(count))
      for i in 0..<Int(count) {
        let ev = unsafe rawEvents[i]
        out.append((fd: unsafe Int32(ev.ident), fflags: unsafe ev.fflags))
      }
      return (out, false)
    }

    private func handleDarwinEvents(
      _ events: [(fd: Int32, fflags: UInt32)]
    ) {
      var needsRescan = false
      for item in events {
        let fd = item.fd
        if fd == wakeReadFD {
          drainWakePipe()
          continue
        }
        guard let target = pathByFD[fd] else { continue }
        let fflags = item.fflags
        if (fflags & UInt32(NOTE_DELETE | NOTE_RENAME)) != 0 {
          removeDarwinWatch(at: target.path)
          needsRescan = true
        }
        if target.isDirectory { needsRescan = true }
        if let names = target.filterFileNames {
          for name in names {
            let filePath = target.logicalFilePaths[name] ?? WatchPath.joinPath(target.path, name)
            let nextStat = POSIXFileIO.fileStat(at: filePath)
            guard nextStat != filteredFileStats[filePath] else { continue }
            filteredFileStats[filePath] = nextStat
            // A parent notification can precede NOTE_DELETE on the replaced vnode. Reopen
            // the path on this rescan so the next in-place edit hits the new descriptor.
            removeDarwinWatch(at: filePath)
            recordChange(
              path: filePath, rootPath: filePath, kind: Self.mapVnodeKind(fflags)
            )
          }
          continue
        }
        let kind = Self.mapVnodeKind(fflags)
        recordChange(
          path: target.path, rootPath: target.rootPath, kind: kind
        )
      }
      if needsRescan && !isStopped && !isPollingFallbackActive {
        let added = syncDarwinWatches(initial: false)
        for item in added {
          let replaced = pending.paths.contains(item.path)
          recordChange(
            path: item.path, rootPath: item.rootPath,
            kind: replaced ? .modified : .created, overrideKind: replaced
          )
        }
      }
    }

    private static func mapVnodeKind(_ fflags: UInt32) -> NativeFileWatchEventKind {
      if (fflags & UInt32(NOTE_DELETE)) != 0 { return .deleted }
      if (fflags & UInt32(NOTE_RENAME)) != 0 { return .renamed }
      if (fflags & UInt32(NOTE_WRITE | NOTE_EXTEND | NOTE_LINK)) != 0 { return .modified }
      return .attributeChanged
    }
  }
#endif
