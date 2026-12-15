#if os(macOS)
  private import AudioToolbox
  private import Synchronization
  #if canImport(Dispatch)
    private import Dispatch
  #endif
  #if canImport(FoundationEssentials)
    package import FoundationEssentials
  #else
    package import Foundation
  #endif

  /// AudioServices opens files and initializes CoreAudio synchronously. Keep all of that
  /// work on one background queue, including disposal of IDs evicted from the bounded cache.
  @safe
  package final class MacSoundEffects: Sendable {
    private struct Cache: Sendable {
      var sounds: [URL: SystemSoundID] = [:]
      var order: [URL] = []

      mutating func sound(for url: URL) -> SystemSoundID? {
        if let sound = sounds[url] { return sound }
        var sound: SystemSoundID = 0
        guard unsafe AudioServicesCreateSystemSoundID(url as CFURL, &sound) == 0 else {
          return nil
        }
        // The default IsUISound=1 honors com.apple.sound.uiaudio.enabled at play time.
        if order.count == 32, let expired = sounds.removeValue(forKey: order.removeFirst()) {
          AudioServicesDisposeSystemSoundID(expired)
        }
        sounds[url] = sound
        order.append(url)
        return sound
      }

      mutating func dispose() {
        for sound in sounds.values { AudioServicesDisposeSystemSoundID(sound) }
        sounds.removeAll()
        order.removeAll()
      }
    }

    private let queue = DispatchQueue(label: "serena.ui-sounds", qos: .userInitiated)
    private let cache = Mutex(Cache())
    private let pending = Mutex<Int?>(0)

    package init() {}

    deinit {
      cache.withLock { $0.dispose() }
    }

    package func play(_ url: URL, completion: (@Sendable () -> Void)? = nil) {
      enqueue { cache in
        guard let sound = cache.sound(for: url) else { return }
        AudioServicesPlaySystemSoundWithCompletion(sound, completion)
      }
    }

    package func beep() {
      enqueue { _ in
        AudioServicesPlaySystemSoundWithCompletion(kSystemSoundID_UserPreferredAlert, nil)
      }
    }

    private func enqueue(_ action: @escaping @Sendable (inout Cache) -> Void) {
      pending.withLock { count in
        guard let size = count, size < 32 else { return }
        count = size + 1
        queue.async { [self] in
          guard pending.withLock({ $0 != nil }) else { return }
          cache.withLock { action(&$0) }
          pending.withLock { $0? -= 1 }
        }
      }
    }

    package func shutdown() {
      pending.withLock { $0 = nil }
      queue.sync { cache.withLock { $0.dispose() } }
    }

    internal func cachedSound(for url: URL) async -> UInt32? {
      await withCheckedContinuation { continuation in
        queue.async { [self] in
          continuation.resume(returning: cache.withLock { $0.sounds[url] })
        }
      }
    }
  }
#endif
