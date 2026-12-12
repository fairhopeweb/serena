# Native desktop verification for phases 50, 55, and 59

Keep the [release review](22-pre-release-engineering-roadmap.md#release-review) open until an
independent reviewer can reproduce each required observation. The lab protocol below separates
physical interaction from [supporting checks](#supporting-checks-and-evidence).

Use dedicated, authorized test desktops with synthetic files, an isolated clipboard, and the
required readers and input methods already provisioned. The live steps open windows. Launcher
also attempts to register a global shortcut. Don't run these checks on a personal desktop,
change settings, grant permissions, or inspect unrelated windows. Record missing prerequisites
as blockers. Use a scheduled lab sleep/wake cycle, not a command that suspends a shared host.

## Prepare the candidate

From the checkout root on each target OS, use Swift 6.4 and the default dependency traits.
Record the clean revision and retain the [packager](../Sources/Serena/Serena.docc/PackagingAndDistribution.md)
summary and artifact digest for each product. Use a fresh output directory for each run.

```sh
git rev-parse HEAD
swift --version
swift run serena-cli package --package-path Examples --product serena-mail --output qa-mail
swift run serena-cli package --package-path Examples --product serena-launcher --output qa-launcher
```

Launch the packaged products separately. Use the default scenes, not `--scene composer-sheet`:
a sheet can't prove that a second native window has its own accessibility tree. Repeat the
checks below for each row. Record the actual window driver and renderer, not just the requested
backend. A dummy display, XWayland on a Wayland desktop, and native X11 are distinct cases.

On Linux, extract each tarball. From its extraction directory, run `cd serena-mail.AppDir`
for Mail or `cd serena-launcher.AppDir` for Launcher before running the session command below.
The [Linux packager](../Sources/SerenaCLIKit/Distribution/LinuxPackager.swift) places `AppRun` inside that directory.

| Session | Packaged launch | Reader and desktop requirements |
| --- | --- | --- |
| macOS 27+ | Launch the `.app` from the package output. | VoiceOver, Cocoa. Check the menu bar item and the [display-link probe](macos-window-display-link.md) separately. |
| Linux Wayland | `SDL_VIDEO_DRIVER=wayland ./AppRun --window` | Orca and a working AT-SPI session bus. Require a native Wayland window. |
| Linux X11 | `SDL_VIDEO_DRIVER=x11 ./AppRun --window` | Orca and AT-SPI. Repeat after moving the window so stale screen coordinates are visible. |
| Windows | From each portable package directory, run `.\serena-mail.exe --window` or `.\serena-launcher.exe --window` in PowerShell. | NVDA and UI Automation. Include the packaged manifest in the mixed-scale check. |

For Wayland, set `SERENA_SDL3_LIB` to the absolute path of a Wayland-enabled SDL3 first. The
bundled `serena-deps` 0.1.2 Linux archives provide X11, not Wayland. A successful XWayland run
doesn't satisfy the native Wayland row. Use Linux x86_64 for the bundled AccessKit path. If the
library or reader connection is unavailable, mark the reader check blocked. For an unpackaged development reproduction only,
run `swift run --package-path Examples serena-mail --window`.

## 50. Verify a reader action in two windows

1. Open [Serena Mail](../Examples/SerenaMail/SerenaMailApp.swift) with its fixture inbox.
   Test both reader-at-launch and delayed activation. For the latter, use a lab session where
   the reader first attaches after the initial render. If the adapter was already active,
   record delayed activation as unverified.
2. Navigate with the reader. Record the announced window, role, and name of
   [**Compose message**](../Examples/SerenaMail/MailThreads.swift) (`mail-toolbar-compose`).
   Invoke its default action through the reader, not a pointer click, synthetic key, or MCP.
   Require exactly one **Compose Message** window while **Serena Mail** stays open.
3. Type `Draft 1` in **Subject**. Move focus to **Message body**, back to **Subject**, then
   between windows. Check that the reader follows focus and reads the edited subject. Invoke
   **Toggle sidebar** in the inbox. Verify only that window changes and the draft remains intact.
4. Close the composer. Check that its controls disappear from reader navigation. Reopen it
   through **Compose message** and repeat the action and focus checks without duplicate events.

If available, record `DesktopWindowStats` counts for submitted updates, headless deliveries,
native deliveries, and dispatched actions separately. [Mail's summary](../Examples/SerenaMail/SerenaMailApp.swift)
doesn't print them. Don't infer counts from speech or count an encoded tree as delivery.

## 55. Verify candidate placement, commit, and cancellation

In the [window composer](../Examples/SerenaMail/MailComposer.swift), repeat each step in
**Subject** (`mail-window-subject`) and **Message body** (`mail-window-body`) with both a
Japanese input method and Chinese Pinyin. Record the engine, version, and conversion mode.
Leave **To** empty. Use the native input method, not pasted text or injected preedit events.

1. Type `AB`, place the caret between the letters, and compose `nihon` for `日本` or `nihao`
   for `你好`. Open the candidate list. Check that marked text appears at the insertion point
   and the list tracks the caret or selected clause, not the field origin.
2. Choose the indicated candidate and commit. Expect `A日本B` or `A你好B` exactly once, with the
   caret before `B`. Start a second conversion and cancel fully. Expect the committed string
   unchanged, no marked text, and no candidate window.
3. Repeat after enough input to scroll the subject horizontally and wrap and scroll the body
   vertically. Move the caret without resizing the field. Note candidate position before and
   after scrolling, and repeat on the second display scale. Record any platform-imposed edge
   placement separately from a stale anchor.
4. Check selection, hit testing, wrapping, caret stops, and logical copy order with `A אב 12 B`.
   Keep the pinned Unicode and shaping checks separate from this live input record.

## 59. Verify packaged desktop behavior

- [ ] In Mail, traverse controls with Tab and Shift-Tab. Scroll the inbox and body. Copy only
      synthetic text between fields. Check focus after closing the composer and returning to Mail.
- [ ] Resize both windows repeatedly, move between displays of different scales, and verify
      text, hit targets, and focus after wake. Record both scale factors. Two same-scale
      displays don't exercise the scale transition.
- [ ] Start [Launcher](../Examples/SerenaLauncher/SerenaLauncherApp.swift) without a named scene.
      On macOS, check hidden-panel startup, open from the tray, dismiss, reopen, and quit.
      On Linux and Windows, verify that the fallback search window accepts input without a tray.
      This is an explicit app fallback, not a successful [tray registration](../Sources/SerenaDesktop/DesktopOSDrivers/SystemTray+LiveDrivers.swift).
- [ ] Quit Mail and relaunch its packaged [desktop lab](../Examples/SerenaMail/MailDesktopLab.swift)
      with `--window --desktop-lab`. On macOS pass the flags to `Contents/MacOS/serena-mail`
      inside the app bundle. On Linux append `--desktop-lab` to the Mail command above; on
      Windows run `.\serena-mail.exe --window --desktop-lab`. Don't use `--scene` for this
      trial: single-scene launches omit the app's declared menu commands.
  - [ ] On macOS invoke **Record command** once from the native application menu. Expect
        `Native commands: 1`. The [native menu driver](../Sources/SerenaDesktop/DesktopOSDrivers/NativeMenu+LiveDrivers.swift)
        is macOS-only. Test **In-window menu → Record command** separately on each OS. Expect
        `In-window commands: 1` and no change to the native count. Record unsupported native
        paths separately; a fallback isn't a native pass.
  - [ ] Type `A` in **Focus probe**. Click **Choose file** and cancel. Expect `Dialog: Cancelled`
        and `Probe focus: yes`. Without clicking the field, type `B`. Repeat and accept one
        synthetic file. Expect `Dialog: Accepted`, `Probe focus: yes` and, after typing `C`,
        `ABC`. Check typing after the OS has returned focus to the window. The label reports
        field focus, not native window activation; a late focus-loss event can still clear it.
        Record `Unavailable` as blocked. The Linux [dialog driver](../Sources/SerenaDesktop/DesktopOSDrivers/FileDialog+LiveDrivers.swift)
        needs `zenity` or `kdialog`.
  - [ ] Drop one synthetic file anywhere in **Desktop lab**. Require `Drops: 1 · Files: 1`
        in that window, not just an SDL event. The lab counts receipts without reading files
        or displaying their paths.
- [ ] Attach the [endurance measurements](22-endurance.md) and the non-skipped macOS display-link
      result. Record `bash scripts/check-starters.sh` on macOS and Linux, and a Windows consumer
      run. Keep offscreen and live measurements separate.

## Supporting checks and evidence

The `3b5012d` integration on arm64 macOS 27.2.1, Apple M5 Pro, Swift 6.4.3 produced an ad hoc
signed `MailLab.app` (`audit=pure, sign=signed, verify=verified`). `codesign --verify --deep
--strict` passed. The executable SHA-256 was
`eb3ecdb8dfdd6e3ad75f8f3039593b9bf44abcdc9e5b2df4f55fc487a9771061`.
`--desktop-lab --snap lab.png --tree lab.json` selected only the 600 × 460 lab. The screenshot
showed the menu, focus field, file chooser, and drop counters without clipping. The seven
`DesktopLabTests` exercise synthetic events and lifecycle changes. Neither check invokes a
system dialog or delivers a native file drop. The [display-link test](macos-window-display-link.md)
ran without skipping and printed `tracking=3, resizing=3`.

In a private Linux arm64 `swift:6.4` container, the packaged Mail app ran under Xvfb X11
with bundled SDL3 3.4.22, and under both X11 and Weston with Ubuntu SDL3 3.4.2. This is a
virtual desktop, not physical display or reader evidence. `ar t` and `nm` showed X11 support
and no Wayland driver in both bundled GNU/Linux archives. Forcing Wayland on the bundled
arm64 build returned `wayland not available` (exit 1). The same binary used the system driver
with `SERENA_SDL3_LIB=/usr/lib/aarch64-linux-gnu/libSDL3.so.0 SDL_VIDEO_DRIVER=wayland`.
The renderer reported Vulkan llvmpipe, LLVM 22.1.2. Two revision-checked presses of
`mail-quoted-disclosure` expanded and collapsed the quoted message. The tree and 4,532 pixels
changed. On X11 an independent window capture showed a populated inbox even when the first
inspector readback was transparent. `InspectorSurfaceCaptureTests` covers the first frame,
resource invalidation, layered drawing, hidden capture, and suboptimal presentation.

`JOBS=4 bash scripts/check-starters.sh` passed on macOS with the same public API. All six
generated consumers built and passed their generated tests. Counter, Workspace, Settings,
Three Pane, and Spotlight HUD produced PNGs and semantic trees. The slim counter is a
build-and-test check without a live launch.

Run these focused checks from the checkout root. Check discovery and skips as well as exit codes.
The mock driver suite targets macOS and Linux. The input tests exercise editing and geometry,
not an operating system candidate window.

```sh
swift test --filter AccessKitBundledTests
swift test --filter AccessKitLiveDriverMockTests
swift test --filter SerenaEditHistoryIMEHTMLTests
swift test --filter activeTextInputAnchorAndCursorStyle
swift test --package-path Examples --filter DesktopLabTests
```

`DesktopLabTests` invokes the declared command action and uses headless dialog responses and
synthetic drop events. It doesn't verify an OS menu, dialog, or native file transfer.

[Linux and macOS CI](../.github/workflows/ci.yml) and the [manual Windows workflow](../.github/workflows/windows.yml)
provide supporting build and test evidence. A packaged Studio PNG from Windows CI, a starter
semantic tree, or a successful adapter probe doesn't establish a live interaction.

For each trial record the date, SHA, package, OS build, hardware, session, renderer, display
scales, reader or input method version, exact steps, expected and observed behavior, and
`pass`, `fail`, or `blocked`. Attach sanitized observations, relevant logs, and an independent
review link. Keep missing or skipped observations open and rerun affected checks on any changed
candidate.
