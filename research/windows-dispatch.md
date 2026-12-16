# Swift 6.4.4 on Windows x64

Serena's main loop waits on the Swift runtime's main queue event alongside the Win32 message
queue. The runtime owns the event. The [Windows bridge](../Sources/CSerenaWindowsMainLoop/SerenaWindowsMainLoop.c)
calls the drain callback once for each successful wait on that event.

## Runtime identity

The x64 installer matches the [WinGet manifest](https://github.com/microsoft/winget-pkgs/blob/master/manifests/s/Swift/Toolchain/6.4.4/Swift.Toolchain.installer.yaml).
The runtime MSI and cabinet match the hashes embedded in the installer.

| Artifact | SHA-256 |
| --- | --- |
| Swift 6.4.4 x64 installer | `ead2fd8269437d2fbb993f076f05d04824a93b685f0d290d0cedf4c35a51a525` |
| `dispatch.dll` (236,032 bytes) | `f8b39fd71546eccfcf2cb440940e5ef70b9e37a71b3e8cd73bdfccaacd9a3b15` |

The x64 PE export table contains `_dispatch_get_main_queue_port_4CF` (ordinal 17) and
`_dispatch_main_queue_callback_4CF` (ordinal 23). Serena resolves both by name. The
[private declarations](https://github.com/swiftlang/swift-corelibs-libdispatch/blob/swift-6.4.4-RELEASE/private/private.h#L196-L215)
specify a pointer-sized handle and a callback that accepts a single pointer. The implementation
[creates an auto-reset event](https://github.com/swiftlang/swift-corelibs-libdispatch/blob/swift-6.4.4-RELEASE/src/queue.c#L6670-L6678)
and [drains the main queue](https://github.com/swiftlang/swift-corelibs-libdispatch/blob/swift-6.4.4-RELEASE/src/queue.c#L7064-L7083).

## Verification

Run `gh workflow run windows.yml` on the revision under test. The
[Windows job](../.github/workflows/windows.yml) checks the installed DLL hash and both exports,
runs the lifecycle executable with native message handling, then packages the executable and
checks idle shutdown with the installed Swift runtime removed from `PATH`. The packager verifies
the staged DLL and the bridge checks the loaded image. Keep both checks and the live probe in
sync with the toolchain pin.
