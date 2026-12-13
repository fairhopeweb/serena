# 22: Review the exported Swift API

Use [check-api.sh](../scripts/check-api.sh) to compare two source trees on the **same host**.
Run it from the candidate checkout with Swift 6.4, Bash, and the dependencies needed for a normal
build. The script builds both the root package and [Macros](../Macros/Package.swift) with their
own dependency resolutions and default traits. Only build revisions you trust.

## Compare a candidate with a revision

Run these commands in the repository root. Set `base` to the revision under review. The candidate
includes uncommitted edits. Both runs use the same [inventory tool](../Tools/API/Sources/API).

```bash
set -o pipefail
base=0d295ad
work=$(mktemp -d)
mkdir "$work/source"
git archive "$base" | tar -x -C "$work/source"
bash scripts/check-api.sh snapshot "$work/base" "$work/source"
bash scripts/check-api.sh snapshot "$work/candidate"
bash scripts/check-api.sh diff "$work/base" "$work/candidate"
```

Each snapshot writes `api.txt` to a fresh output path. The tool refuses to overwrite an existing
inventory. Keep generated inventories outside the repository. Set `SERENA_API_SCRATCH_PATH` to
move the build directory from `.build/api`, and `SERENA_API_JOBS` to change the default of 2 jobs.
The script uses a fresh build for each snapshot because SwiftPM can retain an extension graph
when its last declaration disappears.

| Diff exit | Meaning | Action |
| --- | --- | --- |
| 0 | Identical records | Continue with the external consumer checks. |
| 1 | API drift | Review `-` removals and `+` additions together, including signature changes. |
| 2 | Invalid input or incompatible environment | Fix the error or regenerate both snapshots. |

For optional CI, generate both snapshots on one runner or fetch the approved baseline as a build
artifact for the same platform, architecture, SDK, compiler, and package scope. Run `diff` as a
required step to block any drift, or publish its output for review and treat only exit 1 as
advisory. Archive the candidate inventory with the revision and resolution used for the build.
Repeat on each supported platform. If you can't resolve Macros, set `SERENA_API_SKIP_MACROS=1`
for **both** snapshots and report the missing coverage. A root-only comparison doesn't satisfy
[phase 54](22-pre-release-engineering-roadmap.md#54-host-boundaries-and-public-api).

## Read the inventory

- `product Package/Product -> Module` records each library target that SwiftPM reports. The tool
  reads the manifests with `swift package describe --type json`, not a list of DocC targets.
- `export Module -> …` records explicit whole-module and selective imports. Follow these edges
  from each product to see what clients can name. `public import` alone is not a re-export.
  Keep `@_exported public import` declarations unconditional and on one line. The scanner checks
  SwiftPM-listed sources and rejects unsupported export syntax or conditional exports.
- `Module.Type.member | …` records the compiler's public or open declarations, actor annotations,
  availability, generic and extension constraints, and precise identities. Relationships include
  conformances, inheritance, protocol requirements, and default implementations. The tool requests
  `swift package dump-symbol-graph --skip-synthesized-members`, includes `Module@Other` extension
  graphs, and drops source paths, comments, and graph traversal order. SwiftPM can copy symbols
  from a dependency into the importing module's graph, even if a client can't name them. The tool
  removes these duplicates by precise identifier and records selectively exported types and
  members in their defining modules. Record counts include relationships and export edges.

To test the checker without building Serena, run `swift test --package-path Tools/API` and
`bash scripts/check-api-fixture.sh`. The fixture compiles two small packages, checks that a
commented export doesn't appear, changes a selectively exported property, and removes an
extension from the separate package. It expects exit 0 for an identical inventory and exit 1
with both changes in the diff.

The header checks the graph format, compiler, platform, and package scope. It doesn't verify the
SDK or dependency resolution. A clean diff doesn't establish source or ABI compatibility. Compile
an external consumer to verify import visibility and isolation. Test runtime capabilities on the
relevant OS, even when the declaration is visible everywhere.

## Surface review at `0d295ad`

Apple Swift 6.4.3 on arm64 macOS produced 6,791 records with default traits: 17 product mappings
(16 root libraries and `SerenaMacros`), 29 explicit export edges, 4,348 declaration records, and
2,397 relationships. No declaration record had `open` access. These counts describe this build,
not a cross-platform limit. Review the records themselves, not just totals.

- **Imports and naming.** [Serena](../Sources/Serena/Serena.swift) exports only `SerenaCore`,
  `SerenaDesktop`, and `SerenaUI`. Check the selective UI imports for concrete-host ownership of
  `KeyEvent` and `GlobalShortcutCenter`. With `import SerenaUI` alone, an external Swift 6.4.3
  type check on arm64 macOS accepted both names and `GlobalShortcut` but rejected
  `GlobalShortcutEvent`, `GlobalShortcutConflict`, and `KeyCode`. The raw UI graph includes all
  three. Check explicit annotations for these callback, result, and key types in the external
  app. Inferred arguments don't prove those names are in scope.
- **Access.** `DesktopAppController` and `DesktopWindowStats` are public, but the desktop loop
  accepts the controller and returns stats through package entry points. Tooling uses internal
  callbacks and package result storage. Prefer package visibility unless an external caller needs
  these types. Keep the public launch entry point separate from the loop's driver injection.
- **Isolation.** `DesktopAppLauncher.launch(makeApp:)` takes an `@AppActor` factory. The launch
  itself is synchronous. The graph shows the actor but omits `noasync` on this function. Check
  the source and keep compile-time checks for `App.main()` and tooling launch overloads. Graph
  attributes alone don't verify thread affinity.
- **Availability.** `SerenaWebView` exports configuration, navigation state, and script messages.
  [Driver selection](../Sources/SerenaWebView/WebViewDriverFactory.swift) is platform-specific;
  the Linux and Windows drivers probe for runtime libraries. Keep OS-level driver tests separate
  from API comparisons. A public `WebView` declaration can't prove a live engine is installed.

## Integrated surface review

The `718e691` runtime and macro sources produced 7,288 records on arm64 macOS 27.2.1 with
Apple Swift 6.4.3, default traits and both packages. Compared with `0d295ad`, the diff exited 1
with 566 additions and 69 removals. Fresh snapshots at `7054f39`, `7841980`, `39840f9`,
`691e9c4` and `718e691` matched exactly (diff exit 0). No library product was added or removed. The SHA-256
of `api.txt` including the host-specific header was
`369132b95c3c66ced8a875a710d1578ab2f46858138dbf5c874ad2706b88c5d3`.

- `SerenaHostSPI` accounts for 307 added declaration records and 193 relationships. Of 61
  export edges, `SerenaUI` selectively exports 43 host contracts and `SerenaWebView` exports
  three. The UI surface names the input, shortcut, menu, dialog and notification values needed
  in callbacks. A typed callback doesn't imply that every service center or `ClipboardStore`
  is re-exported. `HostSurfaceTests` uses only `import Serena` for framework
  APIs. The UI and Testing signatures now refer to the interface module, not the SDL driver.
- `DesktopAppController` and `DesktopWindowStats` are package-only. The public launch operation
  remains synchronous, takes an `@AppActor` factory and returns `Void`. In fresh default and
  no-default-trait `SerenaUI` builds, each compiled 12 Serena modules, including `SerenaHostSPI`
  and excluding `SerenaHost`, `SerenaGPU`, `SerenaRef`, `SerenaMetal` and `SerenaMacWindow`.
  Neither had an SDL precompiled module. Artifact downloads are not compiled modules.
- `CodeView` and `SplitDiffView` accept an optional scroll offset. Omitting it gives the list
  control of its wheel position. `CanvasPrimitive.triangle` carries edge coverage and optional
  fourth-vertex geometry. `View.onFileDrop` registers a window-level receiver on `@AppActor`.
  Inspector errors distinguish a stale revision from an action whose delivery is unknown.
- `TextEdit` equality compares UTF-8 bytes and editing state, excluding the derived navigation
  cache. The symbol graph prints `{ get set }` for three properties with observers. These are
  `public internal(set)`, not client-writable. An external `swiftc -typecheck -swift-version 6`
  probe with `import Serena` read `edit.text` successfully. Assignments to `text`, `marks` and
  `selectionSet` each produced `setter is inaccessible` (expected exit 1).
