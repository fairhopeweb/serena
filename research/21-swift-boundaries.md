# Swift and native boundaries

Use Swift 6.4 and its libraries for shared application logic. Keep platform objects, native
handles, and foreign calling conventions inside the target that owns them. `@safe` documents
a checked boundary, not proof that a foreign implementation honors its contract.

## Choose the execution primitive

| Requirement | Implementation | Reason |
| --- | --- | --- |
| Reactive state and layout | `@AppActor`, `Observation` | Serialize application work, without reserving an OS thread. |
| Rendering | [`DedicatedThreadExecutor`](../Sources/SerenaRuntime/Execution/DedicatedThreadExecutor.swift) | A serial Dispatch queue can change workers. The GPU loop needs a stable thread. |
| Local image reads and font discovery | [`BlockingFileIO`](../Sources/SerenaCore/BlockingFileIO.swift) | Dispatch runs blocking calls. Swift Collections `Deque` releases the first waiter without shifting the rest. Cancellation of a queued waiter still searches by identity. |
| Headless executable | [`ToolingProcessMain`](../Sources/SerenaAppTooling/AppRunner+HeadlessMain.swift) | `dispatchMain()` keeps the main queue available to the async factory. Never call it from an embedded app. |
| Process execution | Swift Subprocess and Swift System | Use typed arguments and descriptors. A separate worker handles FFmpeg input so a blocked write doesn't occupy a cooperative executor. |
| Long-lived services | SwiftNIO and Service Lifecycle | Inspector sockets and CLI services have explicit cancellation and shutdown. Keep them out of `SerenaUI`. |

A worker needs an explicit join or detach when the owner can stop from its own callback. A
condition wait must release the lock and start waiting atomically. `NativeWorker` and
`OSConditionLock` isolate those operations. Use `Synchronization.Mutex` and `Atomic` for shared
state that doesn't need a condition wait. See the [thread-affinity and startup probes](21-portability-and-concurrency-audit.md).

The [Windows handoff](../Sources/SerenaHost/Handoff/SingleInstanceHandoff+Windows.swift)
uses one 500 ms deadline for reading a framed request, writing the acknowledgment and waiting
for the client to close. Disconnect can discard unread bytes, so the server waits for EOF,
extra input, cancellation, or the deadline. It drains canceled overlapped I/O before releasing
its storage. The [Windows tests](../Tests/SerenaHostTests/Handoff/WindowsHandoffTests.swift)
exercise delayed reads, unread replies, external stop, and reentrant stop. Run them on Windows;
a parse on another platform doesn't exercise named pipes.

## Review unchecked ownership

The [structure inventory](../scripts/structure-baseline.json) limits unchecked annotations per
file. Review the following obligations when changing these types, even if the count is stable.
The table covers production `@unchecked Sendable` declarations, not test fixtures.

| Owners | Required invariant |
| --- | --- |
| `Cold<Value>`, `EnvironmentValues.Storage` | Copy shared storage before mutating. Values must be sendable or isolated through the environment's actor-aware boxes. |
| `DynamicLibrary`, `StaticFontBlob` | Retain a loaded library through every symbol call. Only borrow font spans from immutable, process-lifetime embedded arrays. |
| `NativeWorker`, `OSConditionLock` | Claim the thread handle once. Keep native synchronization storage at a stable address through the final wait. |
| `DedicatedQueue`, `SingleInstancePOSIXCore`, `WatcherCore` | Synchronize stop and join ownership. Keep worker-confined state on its worker. Don't join while holding its gate. |
| `SDLHandle`, `WGPUHandle` | Typed handles convey identity, not ownership. Host and renderer owners govern thread access and teardown. |
| `AccessKitNativeOpCoordinator` | Serialize adapter operations, including reentrant close. Keep the originating allocator available for late requests. |
| `MetalBufferRef`, `MetalTextureRef`, `MetalDrawableRef` | ARC keeps the object alive. Submission fences and the presentation path govern reuse of its contents. |
| `MetalBinaryArchiveCache.DescriptorSnapshot` | Cache only a distinct descriptor copy. Clear its archive attachment and confine subsequent access to the cache mutex. |

The [HarfBuzz cache](../Sources/SerenaText/Shaping/HarfBuzzBridge+Cache.swift) transfers each
noncopyable font into a mutex with `sending`. Active calls retain the entry across eviction.
Release native handles outside the lookup mutex. Dynamic symbols must remain valid through
font destruction. Verify both [static shaping](22-static-shaping.md) and dynamic loading.

`unsafeBitCast` sites bind C symbols in `DynamicLibrary`, SDL, WebGPU, and AccessKit. A single
binding helper can serve many symbols. Review each C signature against its header, not just
the number of casts. `@_exported` imports determine [client visibility](22-public-api.md).
`_read` and `_modify` borrow storage or preserve copy-on-write uniqueness. The two
`@_disfavoredOverload` sites select launch and environment-object overloads. Check external
consumer compilation and allocation tests before changing any of these compiler-facing choices.

## Keep foreign code local

`ImportPolicyAuditTests` checks visible files in `Sources`, `Examples`, `Plugins`, `Macros`, and
`Tools` against the Swift, native target, and resource allowlists. It skips hidden build paths.
The file check doesn't inspect source strings, the root `Tests` directory, or `scripts`.

| Boundary | Why it exists |
| --- | --- |
| `CAccessKit`, `CSDL3`, `CWebGPU` | C declarations, ABI checks, and native action translation. |
| `CSerenaAccessKitBridge`, `CSerenaSDL3Bridge`, `CSerenaWGPUBridge` | Expose linked symbols from the selected SwiftPM binary variants. |
| `CSerenaAlloc` | Process and allocator counters, secure zeroing, and a benchmark optimization barrier. Check availability flags before interpreting zero. RSS can report zero when unavailable. |
| `CSerenaFonts`, `CSerenaSymbols` | Embed read-only font and symbol bytes with C23 `#embed`. |
| `SerenaMetal`, `SerenaGPU` | Metal and WGSL shader programs are stored in Swift source strings. The GPU executes shader code, not Swift. |
| `scripts/harfbuzz` | Shell and PowerShell stage pinned inputs. A C fixture checks the upstream ABI and glyph output independently of Swift. |
| `scripts/desktop-lab` | Python queries AT-SPI on an isolated X11 session. PowerShell and embedded C# drive Windows UI Automation for the launched Mail process only. Neither is an app dependency. |
| `scripts/*.sh` | Entry points for SwiftPM, DocC, fixture builds, starter consumers, and release checks. The Linux AppDir launcher is a separate generated POSIX shell script. |

The [DocC builder](../Tools/Docs) is a separate Swift package. Its command driver uses Foundation
process APIs so it can reuse staged symbol graphs without resolving the framework dependency
graph. It calls the toolchain's DocC and uses `cksum` to verify generated sidecars. Don't add
those dependencies to the app. The [Linux runtime guide](../Sources/Serena/Serena.docc/TroubleshootingAndPerformance.md#linux-runtime-dependencies)
covers optional desktop helpers.

Use `swift-configuration` for typed reads and overrides. Its dictionary environment provider
captures a snapshot. [SerenaConfiguration](../Sources/SerenaCore/SerenaConfiguration.swift)
requires live lookups, exact-case precedence and padded boolean strings. Test conflicting
spellings as well as the no-value case. For other custom implementations, consult the
[property-list probe](20-property-list-decoder-spike.md) and the [codec and Markdown trials](21-codec-markdown-evidence.md)
before substituting a decoder with different acceptance rules.
