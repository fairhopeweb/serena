# Phase 61: Git review in Studio

[Studio](../Examples/SerenaStudio/SerenaStudioApp.swift) consumes Serena from the separate
[Examples package](../Examples/Package.swift). Run `serena-studio --window --repo PATH` with a
trusted local worktree. Studio reads tracked, unstaged changes relative to the index. It doesn't
need a commit or write the index. A nested path reviews the entire worktree, including changed
submodule revisions. Staged-only changes, untracked files, and dirty files inside submodules are
outside this workflow. Omit `--scene` for native window routing.

## Control decisions

- [SplitDiffView](../Sources/SerenaCode/CodeAndDiffViews+Diff.swift) renders token strips and
  gutters. The [review view](../Examples/SerenaStudio/StudioReviewView.swift) composes an indexed
  `List` with one selectable `Text` per row. The marker belongs to the selection; the optional
  patch number doesn't. Studio omits Git's tab separator after paths that contain spaces and
  preserves tabs in source lines. Selection across unmounted rows isn't required.
- [StudioReview](../Examples/SerenaStudio/StudioReview.swift) owns hunk offsets, the current row,
  and case-sensitive, wrapping search. `TextField.onSubmit` and **Find next** use the same
  action. `ListController.scrollTo` brings the match into view. The view owns the colors and
  binds **Patch numbers** to `@AppStorage` with `.toggleStyle(.checkbox)`.
- Default switch [toggles](../Sources/SerenaUI/Controls/Controls+Toggle.swift) set
  `animatesLayout: false` on [MotionAnimationSpec](../Sources/SerenaMotion/MotionOptions.swift)
  for their container, track, and knob, and animate knob travel with local `visual.offset` from a
  fixed leading inset. Layout geometry snaps immediately across viewport shrinks, grows, and
  sibling shifts, including cached `ObservedSubtree` rows, while preserving knob spring motion,
  track color fades, and unrelated animations. Active explicit transactions (`withAnimation` and
  `.animation(_:value:)`) and explicit `.motion(...)` or non-default `Toggle(..., motion:)` curves
  animate the container, track, knob, and label nodes without custom motion together, including
  inside cached `ObservedSubtree` containers, while preserving custom label `.motion(...)` and
  explicit initializer curves such as `.instant`. The
  [switch resize regressions](../Tests/SerenaUITests/Controls/ToggleResizeRegressionTests.swift)
  verify zero-pixel-diff shrink and grow baselines, cached sibling shifts without re-evaluation,
  unrelated color and opacity animations during resize, toggle retargeting, explicit root motion
  coupling, and clipped `withAnimation` label alignment.
- A click, then a search, then Down Arrow exposed a [list cursor](../Sources/SerenaUI/Collections/ListAndLazyStacks+Selection.swift)
  issue: keyboard navigation must follow the binding even when a pointer cursor is cached.
  Indexed single selection reads the bound row directly. Collection single selection verifies
  the cached ID and searches the full collection if the binding changed. Only multi-selection
  limits its fallback search and range construction to 100,000 rows. The
  [regression tests](../Tests/SerenaUITests/Collections/ListSelectionBindingTests.swift) exercise both
  single-selection paths, including Return at ID 150,000 and Down Arrow at ID 170,000.
- **Inspector** sends `openWindow(id:)` to a declared, non-auto-opening `Window` that shares
  the review model. Explicit `--scene default` and `--scene diff-review` runs omit the button
  because they launch a single window. A `HeadlessSession` doesn't spawn desktop windows. The
  test captures the request through `OpenWindowAction`, resolves its ID in the public scene
  catalog, and mounts that window's actual root in a second session.
- [Git reads](../Examples/SerenaStudio/StudioServices.swift) run outside `@AppActor` with
  external diff and text conversion disabled. Both mounted windows request the same `Attempt`.
  One reads while the other waits. If the reader closes, the surviving window takes over. A new
  attempt doesn't wait for a cancelled read, and stale results can't overwrite it. Both windows
  expose **Refresh** (`review-refresh` in the primary toolbar and `review-inspector-refresh` in
  the inspector header) and bind `StudioReviewView.refreshShortcut` (`Cmd+R` on macOS, `Ctrl+R`
  on Linux and Windows) to `review.reload()`. **Refresh** and the inspector's **Retry** reload
  the active submitted `review.path`, not a pending edit in the path field, clear the current
  cursor and search result, and show pending progress (`review-pending`,
  `review-inspector-pending`, and **Refreshing…**) until the new read completes. An unreadable
  worktree or oversized patch never shows synthetic content. Bounds: 4 MiB of Git output,
  100,000 rows, 16 KiB per row.

## Reproduce

From the checkout root, with Swift 6.4 and `git` on `PATH`:

```sh
swift test --scratch-path /tmp/serena-build-consumer -j 3 --package-path Examples --filter StudioTests
swift test --scratch-path /tmp/serena-build-consumer/ui -j 3 \
  --filter 'ListSelectionBindingTests|listSelectionAndKeyboardNavigation|selectionShrinkBounds|ToggleResizeRegressionTests'
```

[StudioReviewTests](../Examples/Tests/StudioTests/StudioReviewTests.swift) creates a temporary
worktree with a space in its path, stages 4,096 lines, changes the first 2,048 and the last line,
and removes the fixture on exit. It doesn't commit. With Git's default context this gives 4,110
patch lines and two hunks. Search for `needle` to reach `+needle alpha` and `+needle omega`.
Triple-click the latter, toggle **Patch numbers**, and open **Inspector**. Submit a missing path,
then restore the worktree path and choose **Open**. Check that neither window retains a stale match.

To exercise **Refresh** from either window, modify a tracked file in the active worktree. Leave
an unsubmitted path in `review-path` if you want to verify that reload ignores draft edits.
Trigger **Refresh** by clicking `review-refresh` in the primary window or
`review-inspector-refresh` in the inspector, pressing Space while the button has focus, or
pressing `Cmd+R` on macOS or `Ctrl+R` on Linux and Windows even when no control is focused. Both
windows show **Refreshing…** during the read, keep the active repository path in
`review-active-path`, clear the prior selection cursor, and render the updated diff.
[StudioReviewRefreshTests](../Examples/Tests/StudioTests/StudioReviewRefreshTests.swift)
automates these flows, including Caps Lock and superseded in-flight reads.

For a packaged macOS run, build `serena-cli` in the root package's debug configuration first.
The following commands create the same synthetic worktree and an ad hoc signed app under a
fresh temporary directory. Run them from the checkout root. Quit Studio before removing that
directory.

```sh
scratch=/tmp/serena-build-consumer
swift build --scratch-path "$scratch" -j 3 --package-path Examples --product serena-studio
base=$(mktemp -d)
repo="$base/review demo"
mkdir "$repo"
file="$repo/sample rows.txt"
env -i PATH="$PATH" HOME="$base" GIT_CONFIG_NOSYSTEM=1 git -C "$repo" init -q --template=
awk 'BEGIN { for (i=0;i<4096;i++) print "source",i }' > "$file"
env -i PATH="$PATH" HOME="$base" GIT_CONFIG_NOSYSTEM=1 git -C "$repo" add -- 'sample rows.txt'
awk 'BEGIN { for (i=0;i<4096;i++) {
  if (i==2000) print "needle alpha"
  else if (i==4095) print "needle omega"
  else print (i<2048 ? "revision" : "source"),i
} }' > "$file"
.build/debug/serena-cli package --package-path Examples --product serena-studio \
  --binary "$scratch/debug/serena-studio" --format app --display-name StudioReview \
  --bundle-id dev.serena.studioreview --sign - --output "$base/out"
HOME="$base" CFFIXED_USER_HOME="$base" "$base/out/StudioReview.app/Contents/MacOS/serena-studio" \
  --repo "$repo" --window --inspector-sock "$base/review.sock"
```

## Local evidence, 2026-12-12

Source: live integration worktree based on `7c37f92cf7a523c28471293227d74855b564e359`,
including uncommitted framework and Examples changes. Swift 6.4.3, Apple Git 2.54.0, arm64
macOS 27.2.1. The executable digest below identifies the measured build. `3b5012d` identifies
the integrated implementation, not the measured binary. Repeat on the release candidate.

- Strict scoped lint and the debug Studio build exited 0. All 12 Studio tests and five focused
  list tests passed, including the million-row multi-selection limit. The headless run verifies
  exact selected text, keyboard navigation after a click and search, preference storage, pixel
  changes, inspector synchronization, nested paths, gitlink deletion, and missing-path recovery.
  Two gated reload cases deallocated the primary host during a read. The inspector completed
  the read in one case and recovered through **Retry** after a failed takeover in the other.
- The packager's dry run and build exited 0 with `audit=pure, sign=signed, verify=verified`.
  Packaged executable SHA-256: `89406b1fec14cc99207f38e4586b97507e54269519a7e232f115d5935d31f52d`.
  Scripted headless capture from the bundle showed `Match at line 4110`, `+needle omega`, and
  hidden patch numbers. The executable reported `4110 patch lines · 2 hunks`. Both explicit
  scene captures contained `review-root` without `review-window`.
- Live MCP attached directly to the bundle's inspector socket. Each semantic action used a
  fresh `semanticRevision` from the verified window as its `expectedRevision`.
  `serena_perf_metrics` reported `metal-native` on Apple M5 Pro hardware.
  The run invoked **Next hunk**, clicked it again,
  submitted `needle` with Return, and advanced from patch line 4,054 to 4,110. A triple-click
  highlighted `+needle omega` without the gutter. Toggling **Patch numbers** hid the gutter.
  The tree showed the missing-path error and returned to two hunks after reopening the fixture.
  **Inspector** produced `Studio review inspector mounted` from the second window's `onAppear`.
- `serena_a11y_audit` reported zero errors and zero warnings at 1,280 × 800 (142 nodes) and
  800 × 600 (70 nodes). Wait for scrolling to settle before comparing screenshots: the tree
  can report the target row while the rendered list is in motion. These checks don't establish
  native screen reader behavior. Track that in [desktop verification](22-desktop-verification.md).
