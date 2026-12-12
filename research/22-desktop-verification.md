# Native desktop verification for phases 50, 55, and 59

This is a test plan, not a pass record. Keep the [release review](22-pre-release-engineering-roadmap.md#release-review)
open until an independent reviewer can reproduce each required observation on the candidate.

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
The [Linux packager](../Sources/SerenaCLIKit/LinuxPackager.swift) places `AppRun` inside that directory.

| Session | Packaged launch | Reader and desktop requirements |
| --- | --- | --- |
| macOS 27+ | Launch the `.app` from the package output. | VoiceOver, Cocoa. Check the menu bar item and the [display-link probe](macos-window-display-link.md) separately. |
| Linux Wayland | `SDL_VIDEO_DRIVER=wayland ./AppRun --window` | Orca and a working AT-SPI session bus. Require a native Wayland window. |
| Linux X11 | `SDL_VIDEO_DRIVER=x11 ./AppRun --window` | Orca and AT-SPI. Repeat after moving the window so stale screen coordinates are visible. |
| Windows | From each portable package directory, run `.\serena-mail.exe --window` or `.\serena-launcher.exe --window` in PowerShell. | NVDA and UI Automation. Include the packaged manifest in the mixed-scale check. |

Use Linux x86_64 for the bundled AccessKit path. If the library or reader connection is
unavailable, mark the reader check blocked. For an unpackaged development reproduction only,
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
- [ ] Use a packaged consumer that exposes a menu command, a file dialog, and a file-drop
      destination. Invoke the command once, cancel and accept the dialog in separate trials,
      check restored focus each time, and drop a synthetic file. Verify a single receipt in the
      intended window. Mail and Launcher don't expose this workflow. Without a consumer of the
      [file-drop callback](../Sources/SerenaUI/AppHost+Events.swift), record a blocker, not a
      pass from an SDL event alone. The default
      [native menu driver](../Sources/SerenaDesktop/DesktopOSDrivers/NativeMenu+LiveDrivers.swift)
      is macOS-only. On Linux the [dialog driver](../Sources/SerenaDesktop/DesktopOSDrivers/FileDialog+LiveDrivers.swift)
      needs `zenity` or `kdialog`. Record unsupported paths and tested fallbacks separately.
- [ ] Attach the [endurance measurements](22-endurance.md) and the non-skipped macOS display-link
      result. Record `bash scripts/check-starters.sh` on macOS and Linux, and a Windows consumer
      run. Keep offscreen and live measurements separate.

## Supporting checks and evidence

Run these focused checks from the checkout root. Check discovery and skips as well as exit codes.
The mock driver suite targets macOS and Linux. The input tests exercise editing and geometry,
not an operating system candidate window.

```sh
swift test --filter AccessKitBundledTests
swift test --filter AccessKitLiveDriverMockTests
swift test --filter SerenaEditHistoryIMEHTMLTests
swift test --filter activeTextInputAnchorAndCursorStyle
```

[Linux and macOS CI](../.github/workflows/ci.yml) and the [manual Windows workflow](../.github/workflows/windows.yml)
provide supporting build and test evidence. A packaged Studio PNG from Windows CI, a starter
semantic tree, or a successful adapter probe doesn't establish a live interaction.

For each trial record the date, SHA, package, OS build, hardware, session, renderer, display
scales, reader or input method version, exact steps, expected and observed behavior, and
`pass`, `fail`, or `blocked`. Attach sanitized observations, relevant logs, and an independent
review link. Keep missing or skipped observations open and rerun affected checks on any changed
candidate.
