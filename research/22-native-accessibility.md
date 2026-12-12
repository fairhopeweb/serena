# Phase 50: Native accessibility

**Release gate: open.** [Phase 50](22-pre-release-engineering-roadmap.md#50-native-accessibility)
requires observed screen reader behavior on all three desktop platforms. The automated checks below
exercise the bridge without starting a screen reader, changing user settings, or requesting access
to another process.

## Window and callback ownership

[DesktopWindowLoop](../Sources/SerenaDesktop/DesktopWindowLoop+A11y.swift) installs a provider on
the window thread after the first app commit, including for windows opened at runtime. A window
root keeps an interactive view root intact. An unlaid-out window starts with an empty window node.
The [projection](../Sources/SerenaA11y/SemanticTreeDiff.swift) excludes hidden descendants and
falls back to the window root when logical focus is outside the visible tree. Virtualized controls
retain their app-side focus.

Every activation reads the most recent snapshot. Changes made while inactive don't require another
app commit for the reader to see them. Active updates send the changed nodes and current focus.
The [callback registry](../Sources/SerenaA11y/AccessKitCallbacks.swift) assigns a unique generation
to each attachment. It retains the allocator's library image for late requests, not the window or
its callback context. Teardown closes the action queue and retires the generation before freeing
the adapter and destroying the native window. The app channel invokes actions on `@AppActor`.

In the package-only [DesktopWindowStats](../Sources/SerenaDesktop/DesktopAppLauncher.swift),
`a11yUpdatesSubmitted`
counts encoded changes. `a11yHeadlessDeliveries` counts changes without an attached adapter.
`a11yNativeDeliveries` counts full activation responses and consumed native update factories.
The counts don't sum: an inactive provider can skip intermediate commits or activate more than
once. `a11yActionsDispatched` counts actions the app handled, not every incoming request.

## ABI checks

The source for these checks is the bundled `accesskit-c` 0.23.2 `include/accesskit.h`, SHA-256
`1a99c7a8dac2f5b4fa99ab323d0274ab5a3bbac8bee02220ef941cde4d36af4f`. The
[C bridge](../Sources/CSerenaAccessKitBridge/serena_accesskit_bridge.c) asserts the action request
layout, payload tags, action codes, and role widths against that header. The dynamic driver requires
multi-tree symbols because requests include a 16-byte tree ID before the target node.

- **macOS**, header lines 2901–2967: pass a live `NSWindow` with a content view to the subclassing
  adapter on thread 0. Raise the events returned by both update and focus calls. The bundled
  archive installs AccessKit's permanent focus forwarder once on `SDL3Window`, the class exported
  by the bundled arm64 SDL archive. It doesn't modify `NSWindow` or install a method from a dynamic
  override. The override path doesn't establish SDL focus forwarding on its own.
- **Linux**, lines 2992–3042: the Unix constructor takes activation, action, and deactivation
  callbacks and no window pointer. The callbacks can run on another thread. Updates and focus
  calls return void. X11 uses the host's client frame for both bounds because the host doesn't
  report decoration extents. Wayland doesn't supply a global position. Hiding a panel detaches
  the provider; revealing it reinstalls the current tree with a fresh action queue.
- **Windows**, lines 3111–3147: create the HWND hidden, attach the subclass on its owner thread
  before first show or focus, and raise queued events. The subclass handles window focus. With
  software rendering, the host can still extract the HWND from SDL window properties.

## Verification

Test environment: macOS 27.2.1 (26B131), arm64, Swift 6.4.3. The
[activation tests](../Tests/SerenaA11yTests/AccessKitActivationTests.swift) use a C fixture.
All 57 tests in `SerenaA11yTests` passed. The delayed activation probe observed four encodings,
no headless deliveries, and two native factory responses: the current three-node tree, then one
changed node. The fixture exercises the C calling convention, not a live platform reader.
The [desktop tests](../Tests/SerenaDesktopTests/AccessKitWindowLoopTests.swift) exercise focus,
button presses, close, and reopen through the app channel with two mock windows. The opt-in
[Cocoa test](../Tests/SerenaDesktopTests/AccessKitCocoaTests.swift) requires a macOS graphical
session, bundled SDL3 and AccessKit, and no `SERENA_ACCESSKIT_LIB` override.

The four desktop AccessKit tests passed with `SERENA_TEST_ACCESSKIT_COCOA=1`. On two hidden
SDL3 windows and a reopened window, `NSWindow.accessibilityFocusedUIElement` resolved the button
with the updated label. `accessibilityPerformPress()` delivered a click through the native callback
to the owning window's queue. A second test passed a committed Serena button tree to AccessKit,
drained the native action through `DesktopWindowAppState`, and observed the bound counter change
from 0 to 1. The window loop, regression, and hook suites passed 16 tests. These results establish
in-process NSAccessibility delivery and action handling, not VoiceOver announcements.

To reproduce the isolated run with the Swift 6.4.3 release toolchain on macOS, run these commands
from the checkout root. The SwiftPM helper loads only the two built test bundles.

```zsh
scratch=/tmp/serena-build-access
usr=~/Library/Developer/Toolchains/swift-6.4.3-RELEASE.xctoolchain/usr
run_tests() {
  local target=$1
  shift
  local bundle=$scratch/out/Products/Debug/$target.xctest/Contents/MacOS/$target
  DYLD_LIBRARY_PATH=$usr/lib/swift/macosx/testing \
    $usr/libexec/swift/pm/swiftpm-testing-helper --test-bundle-path "$bundle" \
    --testing-library swift-testing --event-stream-output-path "$scratch/$target.events" \
    --event-stream-version 0 "$@"
}
swift build --scratch-path "$scratch" -j 3 --target SerenaA11yTests
swift build --scratch-path "$scratch" -j 3 --target SerenaDesktopTests
run_tests SerenaA11yTests
SERENA_TEST_ACCESSKIT_COCOA=1 run_tests SerenaDesktopTests --filter AccessKit
run_tests SerenaDesktopTests --filter \
  'DesktopWindowLoopTests|DesktopWindowLoopRegressionTests|DesktopLoopHooksTests'
```

## Screen reader checks still required

| OS | Reader | Reader version | Observed behavior |
| --- | --- | --- | --- |
| macOS 27.2.1 | VoiceOver | Not measured | Not run |
| Windows, version not measured | NVDA | Not measured | Not run |
| Linux, distribution not measured | Orca | Not measured | Not run |

For each reader, record the OS build, reader version, and app revision. Open two windows, change a
label before activation, and confirm the reader reports the latest label. Move focus, invoke a
button, and confirm only the owning window changes. Close that window, reopen it, and verify focus
and a second press. Record the native delivery and handled action counts alongside the observed
announcements. Linux and Windows also need target-native build and runtime verification.
