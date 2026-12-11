#if canImport(Darwin)
  private import Darwin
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
        fallbackFromDarwin()
        return
      }
      control.withLock { $0.backend = .kqueue }
      _ = syncDarwinWatches(initial: true)
    }

    func fallbackFromDarwin() {
      closeDarwinWatches()
      if kqFD >= 0 {
        _ = close(kqFD)
        kqFD = -1
      }
      enablePollingFallback()
    }

    @discardableResult
    func syncDarwinWatches(initial: Bool) -> [WatchTarget] {
      let (targets, exceeded) = enumerateTargets(includeFiles: true)
      if exceeded {
        fallbackFromDarwin()
        return []
      }
      let nextPaths = Set(targets.map(\.path))
      for (path, fd) in fdByPath where !nextPaths.contains(path) {
        _ = close(fd)
        fdByPath.removeValue(forKey: path)
        pathByFD.removeValue(forKey: fd)
      }
      var added: [WatchTarget] = []
      for target in targets {
        if let names = target.filterFileNames {
          for name in names {
            let filePath = PackageFileSystem.joinPath(target.path, name)
            if filteredFileStats[filePath] == nil, let st = POSIXFileIO.fileStat(at: filePath) {
              filteredFileStats[filePath] = st
            }
          }
        }
        guard fdByPath[target.path] == nil else { continue }
        let fd = target.path.withCString { cPath in unsafe open(cPath, O_EVTONLY | O_CLOEXEC) }
        guard fd >= 0 else {
          if errno == EMFILE || errno == ENFILE {
            fallbackFromDarwin()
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

    func closeDarwinWatches() {
      for fd in pathByFD.keys { _ = close(fd) }
      pathByFD.removeAll(keepingCapacity: false)
      fdByPath.removeAll(keepingCapacity: false)
      filteredFileStats.removeAll(keepingCapacity: false)
      control.withLock { $0.watchedCount = 0 }
    }

    func runDarwinLoop() {
      let clock = ContinuousClock()
      var pending = PendingWatchBatch()
      while !isStopped {
        if isPollingFallbackActive || kqFD < 0 {
          waitPOSIXFallback(timeoutMs: Int32(fallbackPollIntervalMs))
          if !isStopped { pollFallbackAndEmitIfChanged() }
          continue
        }
        let result = waitKqueue(timeoutMs: pending.remainingMilliseconds(clock: clock))
        if isStopped { break }
        if result.fatalError {
          fallbackFromDarwin()
          continue
        }
        if !result.events.isEmpty {
          handleDarwinEvents(result.events, pending: &pending, clock: clock)
        }
        if let rem = pending.remainingMilliseconds(clock: clock), rem == 0,
          let event = pending.takeEvent(usedPollingFallback: false)
        {
          continuation.yield(event)
        }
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
      _ events: [(fd: Int32, fflags: UInt32)],
      pending: inout PendingWatchBatch,
      clock: ContinuousClock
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
          _ = close(fd)
          pathByFD.removeValue(forKey: fd)
          fdByPath.removeValue(forKey: target.path)
          needsRescan = true
        }
        if target.isDirectory { needsRescan = true }
        if let names = target.filterFileNames {
          for name in names {
            let filePath = PackageFileSystem.joinPath(target.path, name)
            let nextStat = POSIXFileIO.fileStat(at: filePath)
            guard nextStat != filteredFileStats[filePath] else { continue }
            if let nextStat {
              filteredFileStats[filePath] = nextStat
            } else {
              filteredFileStats.removeValue(forKey: filePath)
            }
            pending.record(
              path: filePath, rootPath: filePath, kind: Self.mapVnodeKind(fflags),
              debounceMs: debounceMs, clock: clock
            )
          }
          continue
        }
        let kind = Self.mapVnodeKind(fflags)
        pending.record(
          path: target.path, rootPath: target.rootPath, kind: kind,
          debounceMs: debounceMs, clock: clock
        )
      }
      if needsRescan && !isStopped && !isPollingFallbackActive {
        let added = syncDarwinWatches(initial: false)
        for item in added {
          let replaced = pending.paths.contains(item.path)
          pending.record(
            path: item.path, rootPath: item.rootPath,
            kind: replaced ? .modified : .created,
            debounceMs: debounceMs, clock: clock, overrideKind: replaced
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
