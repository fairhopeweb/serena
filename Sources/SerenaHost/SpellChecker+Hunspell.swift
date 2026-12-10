private import Synchronization

#if os(Linux) && canImport(Glibc)
  private import Glibc
#elseif os(Linux) && canImport(Musl)
  private import Musl
#endif

/// Optional `@safe` `dlopen("libhunspell")` dynamic handle for Linux environments.
@safe
internal final class HunspellDynamicHandle: Sendable {
  #if os(Linux) && (canImport(Glibc) || canImport(Musl))
    private typealias CreateFn =
      @convention(c) (
        UnsafePointer<CChar>?, UnsafePointer<CChar>?
      ) -> UnsafeMutableRawPointer?
    private typealias DestroyFn = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias SpellFn =
      @convention(c) (
        UnsafeMutableRawPointer?, UnsafePointer<CChar>?
      ) -> Int32
    private typealias SuggestFn =
      @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?>?,
        UnsafePointer<CChar>?
      ) -> Int32
    private typealias FreeListFn =
      @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?>?,
        Int32
      ) -> Void
    private typealias AddFn =
      @convention(c) (
        UnsafeMutableRawPointer?, UnsafePointer<CChar>?
      ) -> Int32

    private struct NativeState: Sendable {
      var libBits: UInt
      var handleBits: UInt
      let destroyBits: UInt
      let spellBits: UInt
      let suggestBits: UInt
      let freeListBits: UInt
      let addBits: UInt
    }

    private let state: Mutex<NativeState>

    private init(_ native: NativeState) {
      self.state = Mutex(native)
    }

    deinit {
      state.withLock { current in
        if let h = unsafe UnsafeMutableRawPointer(bitPattern: current.handleBits),
          let sym = unsafe UnsafeMutableRawPointer(bitPattern: current.destroyBits)
        {
          let fn = unsafe unsafeBitCast(sym, to: DestroyFn.self)
          unsafe fn(h)
        }
        if let lib = unsafe UnsafeMutableRawPointer(bitPattern: current.libBits) {
          _ = unsafe dlclose(lib)
        }
        current.handleBits = 0
        current.libBits = 0
      }
    }
  #endif

  static func tryOpenDefault() -> HunspellDynamicHandle? {
    #if os(Linux) && (canImport(Glibc) || canImport(Musl))
      let libNames = ["libhunspell-1.7.so.0", "libhunspell-1.6.so.0", "libhunspell.so"]
      var libBits: UInt = 0
      for name in libNames {
        let bits = name.withCString { cName -> UInt in
          guard let h = unsafe dlopen(cName, RTLD_NOW | RTLD_LOCAL) else { return 0 }
          return UInt(bitPattern: h)
        }
        if bits != 0 {
          libBits = bits
          break
        }
      }
      guard let lib = unsafe UnsafeMutableRawPointer(bitPattern: libBits) else { return nil }
      let lookup: (String) -> UInt = { name in
        name.withCString { cName in
          guard let sym = unsafe dlsym(lib, cName) else { return 0 }
          return UInt(bitPattern: sym)
        }
      }
      let cBits = lookup("Hunspell_create")
      let dBits = lookup("Hunspell_destroy")
      let sBits = lookup("Hunspell_spell")
      let gBits = lookup("Hunspell_suggest")
      let fBits = lookup("Hunspell_free_list")
      let aBits = lookup("Hunspell_add")
      guard cBits != 0, dBits != 0, sBits != 0, gBits != 0, fBits != 0,
        let cSym = unsafe UnsafeMutableRawPointer(bitPattern: cBits)
      else {
        _ = unsafe dlclose(lib)
        return nil
      }
      let dictPairs = [
        ("/usr/share/hunspell/en_US.aff", "/usr/share/hunspell/en_US.dic"),
        ("/usr/share/myspell/dicts/en_US.aff", "/usr/share/myspell/dicts/en_US.dic"),
      ]
      for (aff, dic) in dictPairs {
        let affOk = aff.withCString { unsafe access($0, R_OK) == 0 }
        let dicOk = dic.withCString { unsafe access($0, R_OK) == 0 }
        guard affOk && dicOk else { continue }
        let handleBits = aff.withCString { cAff in
          dic.withCString { cDic -> UInt in
            let createFn = unsafe unsafeBitCast(cSym, to: CreateFn.self)
            guard let handle = unsafe createFn(cAff, cDic) else { return 0 }
            return UInt(bitPattern: handle)
          }
        }
        if handleBits != 0 {
          return HunspellDynamicHandle(
            NativeState(
              libBits: libBits,
              handleBits: handleBits,
              destroyBits: dBits,
              spellBits: sBits,
              suggestBits: gBits,
              freeListBits: fBits,
              addBits: aBits
            )
          )
        }
      }
      _ = unsafe dlclose(lib)
      return nil
    #else
      return nil
    #endif
  }

  func spell(_ word: String) -> Bool {
    #if os(Linux) && (canImport(Glibc) || canImport(Musl))
      return state.withLock { current in
        guard let h = unsafe UnsafeMutableRawPointer(bitPattern: current.handleBits),
          let sym = unsafe UnsafeMutableRawPointer(bitPattern: current.spellBits)
        else {
          return false
        }
        return word.withCString { cWord in
          let fn = unsafe unsafeBitCast(sym, to: SpellFn.self)
          return unsafe fn(h, cWord) != 0
        }
      }
    #else
      _ = word
      return false
    #endif
  }

  func suggest(_ word: String) -> [String] {
    #if os(Linux) && (canImport(Glibc) || canImport(Musl))
      return state.withLock { current in
        guard let h = unsafe UnsafeMutableRawPointer(bitPattern: current.handleBits),
          let gSym = unsafe UnsafeMutableRawPointer(bitPattern: current.suggestBits),
          let fSym = unsafe UnsafeMutableRawPointer(bitPattern: current.freeListBits)
        else {
          return []
        }
        var rawList: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
        let count = word.withCString { cWord in
          let suggestFn = unsafe unsafeBitCast(gSym, to: SuggestFn.self)
          return unsafe suggestFn(h, &rawList, cWord)
        }
        defer {
          if unsafe rawList != nil {
            let freeListFn = unsafe unsafeBitCast(fSym, to: FreeListFn.self)
            unsafe freeListFn(h, &rawList, max(count, 0))
          }
        }
        guard count > 0, let list = unsafe rawList else { return [] }
        var out: [String] = []
        out.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
          if let cStr = unsafe list[i] {
            out.append(unsafe String(cString: cStr))
          }
        }
        return out
      }
    #else
      _ = word
      return []
    #endif
  }

  func addWord(_ word: String) {
    #if os(Linux) && (canImport(Glibc) || canImport(Musl))
      state.withLock { current in
        guard let h = unsafe UnsafeMutableRawPointer(bitPattern: current.handleBits),
          let sym = unsafe UnsafeMutableRawPointer(bitPattern: current.addBits)
        else { return }
        _ = word.withCString { cWord in
          let addFn = unsafe unsafeBitCast(sym, to: AddFn.self)
          return unsafe addFn(h, cWord)
        }
      }
    #else
      _ = word
    #endif
  }
}
