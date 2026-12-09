# 15 — Layout Engine & Veteran macOS/iOS Desktop App Fidelity Audit

**Status:** Built & Verified (Phases 31–34)  
**Baseline Audited:** Serena `ba6e9e0` (`SerenaLayout`, `SerenaUI`, `SerenaHost`, `SerenaMetal`, `SerenaKit`) vs. `../rune/crates/rune-taffy/` (Taffy 0.15)  
**Target Bar:** Pixel-perfect recreations of flagship veteran desktop apps — **Mimestream Mail** (3-pane mail client), **macOS System Settings** (sidebar + inset grouped forms + search + popovers), and **Linear / Xcode**.

---

## 1. Executive Verdict

Serena's **high-level SwiftUI API vocabulary** (`NavigationSplitView`, `Grid`/`GridRow`, `Table`, `Form`, `Layout` protocol, `ViewThatFits`, `List`, `.sheet`/`.popover`/`.inspector`, `SymbolCatalog`) is already richer than raw CSS-style frameworks, and `SerenaLayout`'s zero-ARC `~Copyable` `LayoutStore` arena, `ExplanationRecord` diagnostics, and Fenwick-tree `VariableHeightIndex` are strong engineering foundations.

However, **building a genuinely pixel-perfect Mimestream or macOS System Settings today hits real solver gaps, subtle SwiftUI layout semantic divergences, and desktop window-chrome blockers**:

1. **Core CSS solver gaps vs. `rune-taffy` (Taffy 0.15):** No text baselines (`AlignItems.baseline`), no intrinsic sizing keywords (`min-content`/`max-content`/`fit-content`), no `flex-basis` / `align-content` / `margin: auto` / `order`, no one-to-one two-way `aspectRatio` clamping, no RTL mirroring (`EdgeInsets(leading:trailing:)` is strictly a physical left/right alias), no `justifyItems`/`justifySelf` or `minmax()`/`repeat(auto-fill)` in CSS Grid, and an over-strict `CacheEntry.matches` key that invalidates clean siblings whenever a parent's available height shifts by 1 pt.
2. **Broken or divergent SwiftUI layout semantics in `SerenaUI`:** `.firstTextBaseline` maps to `.start` (top); `.fixedSize(horizontal:vertical:)` only sets `flexShrink = 0` without proposing ideal width (so `Text` still wraps); `.layoutPriority(1)` sets `flexGrow = 1` (stretching short timestamps like a `Spacer`); `ZStack` sizes strictly to child `0`; and `CustomLayout`/`ViewThatFits`/`DeclarativeGrid` rely on ephemeral `LayoutStore` probes (`O(4^D)` when nested) plus 1-frame `previousLayoutRect` retry loops.
3. **Desktop app & macOS chrome blockers:** No unified/transparent titlebar (`fullSizeContentView`), no traffic-light safe-area insets (`EnvironmentValues.safeAreaInsets` is always `.zero`), no window drag regions (`SDL_SetWindowHitTest`), `WindowConfig.minSize` is ignored, no `.cursor(_:)` modifier (`ewResize`/`nsResize` unreachable from views), no tear-free live-resize transaction sync (`presentsWithTransaction`), non-portal `Picker(.menu)` clipped by `Form`/`ScrollView`, missing `LabeledContent` / Form-adaptive controls, no read-only `.textSelection(.enabled)` or real inline links, and missing global keyboard focus rings (only 5 controls render focus rings).

---

## 2. `SerenaLayout` Solver Audit & Comparison vs. `rune-taffy`

### 2.1 Architectural Strengths (`Sources/SerenaLayout/`)
- **Zero-ARC flat arena:** `LayoutStore` (`LayoutStore.swift:13-59`) is `~Copyable` over Swift 6.4 `UniqueArray` buffers with stack-segmented reusable scratch arenas (`flexItemsScratch`, `flexLinesScratch`, `gridItemsScratch`, `gridTracksScratch`, `gridOccupiedScratch`), keeping layout solves allocation-free on steady frames.
- **Built-in agent diagnostics:** Zero-ARC POD `ExplanationRecord`s (`LayoutExplanation.swift:76-224`) capture sizing causes during `computeLayout` for on-demand `layout.explain`.
- **First-class virtualization & scroll math:** `VariableHeightIndex` (`VariableHeightIndex.swift:8-314`, lazy Fenwick tree with binary lifting & anchor-locked height updates), `StickySectionMath` (`StickySectionMath.swift:46-209`, `O(log S)`), and `ScrollSnapPlanner` (`ScrollSnapPlanner.swift:11-258`).
- **Selective dirty propagation:** `markDirty(_:)` (`LayoutStore.swift:259-274`) walks strictly `O(depth)` up the ancestor chain.

### 2.2 Verified Solver Gaps & Edge Cases

| Subsystem | Verified Gap / Defect | Exact Citation |
| --- | --- | --- |
| **Flexbox** | No reverse directions (`rowReverse`/`columnReverse`) or `wrapReverse` | `CompactStyle.swift:176-185` |
| **Flexbox** | No multi-line `alignContent`; wrapped lines stack unconditionally from `insetCrossStart` and only stretch single unwrapped lines | `CompactStyle.swift:248-273`, `FlexPositioning.swift:255-259, 302, 376` |
| **Flexbox** | Zero baseline alignment: `AlignItems` lacks `.baseline`, `SolveResult` lacks baselines, `LeafMeasure` returns `SIMD2<Float>` only | `CompactStyle.swift:188-193`, `LayoutArenaTypes.swift:20-36`, `LayoutStore.swift:6` |
| **Flexbox** | No `flexBasis` and no CSS automatic minimum size (`min-width: auto`); flex items with `flexShrink > 0` collapse down to `0 pt` unless `.flexShrink(0)` is explicit | `FlexSolver.swift:264-274, 300-330` |
| **Sizing & Aspect Ratio** | `resolveBox` clamps the derived axis to `[min, max]` without transferring that clamp back to the driving axis; `solveLeaf` ignores `aspectRatio` when both axes are `.auto` and measured non-zero; `stretchFlexLineItems` skips cross-axis stretch whenever `aspectRatio != nil` | `BlockSolver.swift:101-117, 211-219`, `FlexPositioning.swift:270-273` |
| **Intrinsic Keywords** | `Dimension` only has `.auto`/`.points`/`.percent`; `SolveInput` lacks `AvailableSpace.{definite, minContent, maxContent}` | `CompactStyle.swift:216-220`, `LayoutArenaTypes.swift:9-18` |
| **RTL & Box Model** | `EdgeInsets(leading:trailing:)` never flips for RTL (physical left/right alias only); no `layoutDirection`, no `margin: auto`, no `box-sizing`, no `order`, no `overflow` (forcing `ScrollView+Layout.swift:349-367` to mutate child `flexShrink = 0`) | `BlockSolver.swift:65-70, 296, 368-369`, `FlexPositioning.swift:313, 325, 374`, `GridSolver.swift:331-332` |
| **Z-Ordering** | Sibling-only `zIndex` sorting (`RenderPipeline+Scroll.swift:250-290`); no CSS stacking contexts | `RenderPipeline+Scroll.swift:250-290` |
| **CSS Grid** | Only `.points`/`.fr`/`.auto` tracks; missing `minmax()`, `repeat(auto-fill/auto-fit)`, `.percent()`, `fit-content()`, `grid-template-areas`, explicit line placement (`colStart/End`, `rowStart/End`), `grid-auto-flow: column \| dense`, implicit track sizing (hardcoded `.auto`), and `justifyItems`/`justifySelf` (forcing extra flex wrappers in `DeclarativeGrid+Solver.swift:351-371`) | `CompactStyle.swift:240-244, 271-272`, `GridSolver.swift:284, 299, 335, 370-382` |
| **CSS Grid Sizing** | Spanning items ignore pure `fr` tracks (`GridTrackSizing.swift:26-54, 176-179`); `resolveGridColumns` checks `box.definiteW` instead of `box.availInnerW` (line 56); `measureGridItemWidth` passes full `availInnerW` to `.auto` columns (line 233) | `GridTrackSizing.swift:26-56, 176-180, 222-247` |
| **Cache & Complexity** | `CacheEntry.matches` requires exact `availableWidth`/`availableHeight` equality even when `knownWidth`/`knownHeight` are definite — shifting a container's height by 1 pt invalidates every clean sibling; 4-slot FIFO `MeasureCacheRing` thrashes on Flex-in-Grid; `SubtreeLayoutMeasurer` creates fresh ephemeral `LayoutStore`s (`O(4^D)` when nested) | `LayoutArenaTypes.swift:63-73, 117-162`, `FlexPositioning.swift:332-341`, `CustomLayout+Support.swift:218-296`, `CustomLayout+BuiltIns.swift:228-276` |

### 2.3 Comparison: `SerenaLayout` vs. `../rune/crates/rune-taffy/`

| Capability | `SerenaLayout` (Pure Swift) | `rune-taffy` (Compact Wrapper over Taffy 0.15) |
| --- | --- | --- |
| Solver completeness | MVP subset (~1.7k LOC): basic Flex/Grid/Block/Absolute | Full Taffy 0.15 CSS Flexbox, Grid, Block, OOF (`Cargo.toml:15`) |
| Inline style size | ~224 B inline `CompactStyle` (`CompactStyle.swift:248-273`) | 64 B inline (1 cache line) + cold `Option<Box<Style>>` spill (`src/style/mod.rs:345-370`) |
| Measurement cache | 1 final + 4-slot FIFO `MeasureCacheRing`; keys include `avail` even when `known` is definite | 96 B inline 9-slot second-chance clock `CompactCache`; `mixed_cache_key` ignores `avail` when `known` is `Some` (`src/cache.rs:1-78`) |
| Baseline alignment | None | Full `AlignItemsKeyword::Baseline` + cached `first_baseline` (`src/style/mod.rs:225`, `src/cache.rs:6`) |
| Intrinsic keywords & `fit-content` | None | `min-content`, `max-content`, `fit-content` + `fit_content_row_limit` (`src/view.rs:31-62`) |
| `aspect-ratio` min/max transfer | One-way only (`BlockSolver.swift:101-117`) | Full CSS Sizing 4 pre-clamped two-way transfer (`src/aspect.rs:1-103`) |
| Grid features | `points`/`fr`/`auto`, `colSpan`/`rowSpan`, single `alignItems` | Full CSS Grid (`minmax`, `repeat(auto-fill/fit)`, areas, explicit lines, `justify-items/self`, `grid-auto-flow`) |
| RTL / `box-sizing` / `margin: auto` / `overflow` | None | Full (`Direction::Ltr/Rtl`, `BoxSizing`, `LengthPercentageAuto`, `Overflow`, `scrollbar_width`) |
| Virtualization / sticky / snap / explanations | Built-in `VariableHeightIndex`, `StickySectionMath`, `ScrollSnapPlanner`, `LayoutExplanation` | Handled higher up in Rune (not in `rune-taffy`) |

---

## 3. `SerenaUI` Layout Primitives & Semantic Discrepancies Audit

| API / Feature | Current Status | Verified Evidence & Impact |
| --- | --- | --- |
| `.firstTextBaseline` / `.lastTextBaseline` | **Stubbed / Missing** | `VerticalAlignment` lacks `.lastTextBaseline` (`AlignmentAndGeometry.swift:38-45`); `.firstTextBaseline` maps directly to `.start` (top) (`AlignmentAndGeometry.swift:49, 58`, `CustomLayout+BuiltIns.swift:334-335`); `LayoutSubview.dimensions(in:)` returns plain `SIMD2<Float>`, not `ViewDimensions`. |
| `.fixedSize(horizontal:vertical:)` | **Broken semantics** | `LayoutContainers+Layers.swift:359-377` only sets `flexShrink = 0` and clears `maxWidth`/`maxHeight`; never proposes unconstrained `nil` width, so `Text.fixedSize(horizontal: true, vertical: false)` still wraps. |
| `.layoutPriority(_:)` | **Divergent semantics** | In `HStack`/`VStack` (`LayoutContainers+Layers.swift:380-405`), `.layoutPriority(1)` sets `flexGrow = 1`, making `Text("10:42 AM").layoutPriority(1)` expand like a `Spacer`! True SwiftUI priority distribution only runs inside `HStackLayout`/`VStackLayout` (`CustomLayout+BuiltIns.swift:245-279`). |
| `ZStack` sizing | **Child-0-only** | `Primitives.swift:225-250` wraps children `1..<count` in `position: .absolute`, sizing `ZStack` strictly to child `0` rather than the union of all children. |
| `CustomLayout` / `ViewThatFits` / `DeclarativeGrid` / `Popover` | **1-frame lag + retry loop** | Read `session.previousLayoutRect(for:)` during lowering (`CustomLayout.swift:383`, `ViewThatFits.swift:134`, `Presentations+Popover.swift:255`), requiring up to 4 retry commits (`LayoutContainers.swift:235`) on mount/resize. |
| `LabeledContent`, `.listStyle`, `.listRowSeparator`, `.listRowInsets`, `.listRowBackground`, `.formStyle` | **Missing** | `0` matches across `Sources/`; declarative `List` hardcodes 1 pt dividers and row padding (`ListAndLazyStacks+Declarative.swift:195-208, 231-245`). |
| `.truncationMode`, `.minimumScaleFactor`, `.baselineOffset` | **Missing (tail `"..."` only)** | `TextLayoutEngine+Finalize.swift:16, 43-64` hardcodes tail truncation with three ASCII dots `...` instead of U+2026 `…`; no `.head`/`.middle` truncation, dynamic font scaling, or baseline shift. |
| `.safeAreaInset`, `.ignoresSafeArea`, `.containerRelativeFrame`, `.contentMargins`, `.alignmentGuide`, `.layoutDirection` | **Missing** | `0` matches across `Sources/`; `EnvironmentValues.safeAreaInsets` (`EnvironmentValues.swift:197`) is never populated by `SerenaHost` or `DesktopWindowLoop` (always `.zero`). |
| `.textSelection(.enabled)` & inline links | **Missing** | `AppHost+TextSelection.swift:19-32` requires editable `textEditBinding` (read-only `Text` cannot be selected/copied); `SerenaTextAttributes` has no `link` attribute (`MarkdownView.swift:201-237` fakes link hits with equal-width `HStack` boxes). |
| Virtualized `List` variable row auto-measurement | **Unwired** | `List.lowerRows` (`ListAndLazyStacks.swift:375`) locks every row height to `estimatedRowHeight`; `ListController.reportMeasuredHeight` (`line 108`) is never called by `List` or `SerenaAppHost`. |
| Standalone `.toolbar` bug | **Drops `.destructiveAction`** | `Presentations+ToolbarLowering.swift:238-241` omits `.destructiveAction` outside `NavigationStack`. |

---

## 4. Concrete Flagship App Walkthroughs

### 4.1 Blueprint A — **Mimestream Mail** (3-Pane macOS Productivity App)
1. **Unified Titlebar / Toolbar + Traffic-Light Safe Area (Blocker):** `SDL3WindowHost+Surface.swift:184-212` only has standard OS chrome or `SERENA_SDL_WINDOW_BORDERLESS` (stripping traffic lights, rounded corners, and shadow). No `fullSizeContentView`/`titlebarAppearsTransparent`, no traffic-light inset reporting, no `SDL_SetWindowHitTest` drag regions. `NavigationSplitView` (`NavigationSplitView.swift:86-99, 129-158`) unconditionally inserts a 36 pt opaque `splitHeaderBar` above all three columns.
2. **Draggable 3-Pane Split Dividers with Point Constraints (Blocker):** `NavigationSplitView` (`lines 32-71`) uses fixed column widths and non-draggable `Divider()`s with no `.navigationSplitViewColumnWidth(min:ideal:max:)`. `SerenaKit.SplitPane` (`NavigationAndChrome.swift:323-471`) is ratio-based (stretching sidebars on resize), draws a thick 6 pt bar, jumps to 50% on click-without-drag (`lines 456-463`), and shows `.pointer` instead of `.ewResize`.
3. **Grouped Sidebar (High Friction):** `Material` blurs intra-window only (no desktop vibrancy); `NavigationSplitView` hardcodes `surfaceSubtle` sidebar fill (`line 95`); `Section` lacks `isExpanded: Binding<Bool>`; declarative `List` hardcodes dividers and lacks keyboard Up/Down arrow navigation (`ListAndLazyStacks+Declarative.swift:99-172`).
4. **High-Density Message List (Partial / Friction):** Multi-select (`Cmd+Click`, `Shift+Click`, `Cmd+A`, arrow keys) works in virtualized `List` (`ListAndLazyStacks+Selection.swift:96-199`), **but** lacks rubber-band marquee selection, automatic variable-height row measurement, inactive-window dimmed selection, typographic `…`, `.truncationMode(.middle)`, and non-stretching `.layoutPriority(1)`. `.swipeActions` (`SwipeActions.swift:85-296`) hardcodes `revealWidth = 96.0`, lacks spring snap-back, and ignores macOS two-finger trackpad horizontal scroll gestures.
5. **Search Bar with Token Chips (Blocker):** `.searchable` (`Presentations+ToolbarSearch.swift:53, 337-352`) binds a plain `String` inside a fixed 190 pt box — no `tokens:` binding, inline chips, suggestions popover, or search scopes.
6. **Message Detail Pane & Multi-Window Composer (Blocker):** No read-only or cross-paragraph text selection, no glyph-accurate inline clickable links, and no `@Environment(\.openWindow)` runtime secondary window creation (`DesktopWindowLoop.swift:60-63` opens windows only at launch).

### 4.2 Blueprint B — **macOS System Settings** (Sidebar + Inset Grouped `Form` + Popovers/Sheets)
1. **Inset Grouped `Form` Row Alignment (High Friction):** No `LabeledContent`; `Toggle`, `Slider`, and `Stepper` completely ignore `EnvironmentValues.isInForm` (`StructuralContainers.swift:194`) — `Toggle` puts a 52×30 track on the **leading** edge (`Controls+Toggle.swift:171-177`), `Slider` stacks its label vertically above the track (`Controls.swift:116-135`), `Stepper` lacks `Spacer()` separation and uses 28×28 square buttons (`Controls.swift:415-428`), and `insertFormRowDividers` (`StructuralContainers.swift:126-156`) cannot inset dividers from leading icons.
2. **`Picker(.menu)` Clipped Inside `Form` / `ScrollView` (Blocker):** `Picker(.menu)` (`Controls+PickerMenu.swift:103-138, 230-268`) renders in a **non-portal local `position: .absolute` layer**, so `Form`'s `ScrollView` (`clipToBounds: true`) clips menus near the bottom of cards/viewport, with no edge flipping, no outside-click backdrop, and no keyboard typeahead.
3. **`NavigationStack` & `DisclosureGroup` Polish (Partial):** `NavigationStack` hardcodes `"Back"` (`NavigationStack+Bar.swift:344`) instead of previous title/breadcrumbs, lacks horizontal push/pop transition, and stacks a 44 pt bar under `NavigationSplitView`'s 36 pt bar (80 pt double bar). `DisclosureGroup` (`StructuralContainers.swift:278-284`) snaps without height-clip/chevron animation.
4. **Global Keyboard Focus Rings (Blocker):** Only 5 components draw `theme.palette.focusRing` (`Button`/`Surface`, `TextField`/`SecureField`/`TextEditor`, switch `Toggle`). `Slider`, `Checkbox`, `Stepper`, `RadioGroup`, `Picker`, `DisclosureGroup`, `NavigationLink`, `Link`, and `List` rows display **zero focus indicator** during Tab navigation.

---

## 5. Windowing & Desktop Chrome Layout Gaps (`SerenaHost` & `SerenaMetal`)

1. **No `fullSizeContentView` / traffic-light safe area:** `SDL3DriverProcs.swift:335-354` does not load `SDL_GetWindowSafeArea`, `SDL_SetWindowHitTest`, `SDL_SetWindowMinimumSize`, `SDL_SetWindowMaximumSize`, or `SDL_SetWindowResizable`; `DesktopWindowLoop.swift:148-154` does not forward `minSize`/`resizable`/`decorations`/`transparent` into `WindowConfig`.
2. **`WindowConfig.minSize` silently ignored (`HostEvents.swift:301`, `SDL3WindowHost.swift:56-133`):** Windows can be dragged down to 1×1 px; `maxSize` does not exist.
3. **Cursors half-wired:** `SerenaHost` loads 9 SDL3 system cursors (`SDL3Driver.swift:399-440`), missing `grab`/`grabbing`/`colResize`/`rowResize`/`nwseResize`/`neswResize`, and `SerenaUI` has **no `.cursor(_:)` modifier** — `AppHost+Window.swift:203-231` hardcodes only `.text`/`.pointer`/`.default`, leaving `.ewResize`/`.nsResize`/`.move`/`.notAllowed` completely unreachable.
4. **Live resize tear/lag on macOS:** Resize hops asynchronously across Thread 0 -> `@AppActor` -> `@RenderActor` (`DesktopWindowLoop.swift:387`, `DesktopWindowLoop+Workers.swift:86-223`), `MetalLayerBridge.configure` (`MetalEncoder.swift:39-71`) never sets `caLayer.presentsWithTransaction = true`, and `SDL_AddEventWatch` is not wired for macOS modal live-resize tracking loops.

---

## 6. Prioritized Engineering Roadmap (Proposed Phases 31–34)

### Phase A — Core `SerenaLayout` Spec & Cache Hardening (Close Gap vs. Taffy)
- **Scope:** `Sources/SerenaLayout/`
- Add `AvailableSpace` (`.definite`, `.minContent`, `.maxContent`), upgrade `MeasureCacheRing` to a 9-slot second-chance clock cache with `mixed_cache_key` (ignoring `avail` when `known` is definite so clean siblings never invalidate on 1 pt parent height shifts).
- Extend `LeafMeasure` & `SolveResult` with `firstBaseline`/`lastBaseline`; implement `AlignItems.firstBaseline`/`.lastBaseline` in Flex & Grid.
- Complete Flexbox (`flexBasis`, `alignContent`, `rowReverse`/`columnReverse`/`wrapReverse`, `margin: auto`, `overflow`, `min-width: auto` clamping, two-way CSS Sizing 4 `aspectRatio` clamp transfer) and CSS Grid (`justifyItems`/`justifySelf`, `minmax()`, `.percent()`, `fit-content()`, `repeat(auto-fill/auto-fit)`, explicit line placement, spanning `fr` minimums, `availInnerW` fallback).
- Add `LayoutDirection` (`.ltr`/`.rtl`) mirroring across Flex, Grid, Block, and Absolute solvers.
- **Exit Gate:** Port `rune-taffy`'s `aspect_tests`, `fit_content_tests`, `grid_tests`, plus baseline, RTL, and `O(dirty)` sibling cache-preservation benchmarks.

### Phase B — True SwiftUI Layout Protocol Integration & Text/Modifier Parity
- **Scope:** `Sources/SerenaUI/`, `Sources/SerenaText/`
- Fix `.fixedSize(horizontal:vertical:)` (true unconstrained ideal probe), `.layoutPriority(_:)` (two-pass priority allocation inside `FlexSolver` without `flexGrow`), union-of-all-children `ZStack` sizing, and `ViewDimensions` + `.alignmentGuide` + real `.firstTextBaseline`/`.lastTextBaseline`.
- Move `CustomLayout`, `ViewThatFits`, and `DeclarativeGrid` measurement into `LayoutStore` callbacks during `computeLayout` (eliminating `SubtreeLayoutMeasurer` ephemeral stores and 1-frame `previousLayoutRect` retry loops).
- Add `.truncationMode(.head/.middle/.tail)` with real U+2026 `…`, `.minimumScaleFactor`, `.baselineOffset`, `.safeAreaInset`, `.ignoresSafeArea`, `.containerRelativeFrame`, `.contentMargins`, `.environment(\.layoutDirection, ...)`, read-only `.textSelection(.enabled)` across paragraphs, and glyph-accurate `LinkAttribute` hit-testing.
- **Exit Gate:** Zero-retry frame-0 convergence for `CustomLayout`/`ViewThatFits`/`Grid`/`Popover`; mixed-size baseline alignment pixel tests; `.head`/`.middle`/`.tail` U+2026 truncation tests.

### Phase C — Desktop Windowing, Unified Chrome, Cursors, & Tear-Free Live Resize
- **Scope:** `Sources/SerenaHost/`, `Sources/SerenaMetal/`, `Sources/SerenaUI/`
- Wire `SDL_SetWindowMinimumSize`/`MaximumSize`/`HitTest`/`GetWindowSafeArea`; add `TitlebarStyle` (`.standard`, `.unified`, `.hiddenTitleBar`), a thin macOS Cocoa leaf configuring `fullSizeContentView` + `titlebarAppearsTransparent` + publishing traffic-light rects into `EnvironmentValues.safeAreaInsets`, `.windowStyle(...)`, `.windowDragRegion()`, and `@Environment(\.openWindow)` runtime secondary windows.
- Add `.cursor(_:)` / `.pointerStyle(_:)` in `SerenaUI`, extend `CursorStyle` (`grab`, `grabbing`, `colResize`, `rowResize`, `nwseResize`, `neswResize`), and honor node cursor overrides in `AppHost+Window.swift`.
- Wire `SDL_AddEventWatch` + `caLayer.presentsWithTransaction = true` during macOS interactive live resize.
- **Exit Gate:** Unified titlebar traffic-light clearance, draggable titlebar, min/max window clamping, `.ewResize` cursor on split dividers, and zero-tear corner drag-resize proof on macOS.

### Phase D — Flagship macOS Controls & Reference Replicas (`Mimestream` & `System Settings`)
- **Scope:** `Sources/SerenaUI/`, `Sources/SerenaKit/`, `Examples/`
- Upgrade `NavigationSplitView` to point-based `.navigationSplitViewColumnWidth(min:ideal:max:)`, 1 pt dividers with 8 pt invisible hit slop + `.colResize` cursor, collapsible sidebar without forced opaque header bar, and unified column toolbars.
- Migrate `Picker(.menu)` onto `collectedPresentationOverlays` (`AnchorGeometry.resolve`, backdrop dismiss, keyboard typeahead); add `LabeledContent`, `FormStyle`, `ListStyle` (`.sidebar`/`.inset`/`.insetGrouped`/`.plain`), `.listRowSeparator`/`.listRowInsets`, and `isInForm`-adaptive `Toggle`/`Slider`/`Stepper`/`Picker`.
- Add global outset focus-ring rendering for every `.focusable` control in `RenderPipeline`, wire automatic post-layout `reportMeasuredHeight` for variable-height virtualized `List`, add keyboard nav to declarative `List`, two-finger trackpad scroll to `.swipeActions`, search tokens to `.searchable`, smooth `DisclosureGroup` height/chevron transitions, and fix `.destructiveAction` in standalone `.toolbar`.
- **Exit Gate:** Two reference apps in `Examples/` — a 3-pane **Mimestream-grade Mail client** and a **macOS System Settings replica** — passing pixel inspector verification, full-keyboard Tab audit, 120 Hz scroll/resize traces, and macOS + Linux CI green.

---

## 7. Implementation Verification Summary (Phases 31–34)

- **Phase 31 (`SerenaLayout` Spec & Cache Hardening):** Shipped `AvailableSpace`, 9-slot second-chance `MeasureCacheRing` with definite-known sibling cache preservation, `firstBaseline`/`lastBaseline`, full Flexbox (`flexBasis`, `alignContent`, reverse/wrap-reverse, `margin: auto`, `min-width: auto`, CSS Sizing 4 two-way `aspectRatio`), CSS Grid (`justifyItems`/`justifySelf`, `minmax()`, `fit-content()`, `repeat(auto-fill/auto-fit)`, explicit lines), and full `LayoutDirection` RTL mirroring.
- **Phase 32 (`SerenaUI` Layout Semantics, Selection, & Links):** Shipped true unconstrained `.fixedSize`, two-pass `.layoutPriority(_:)`, union-of-children `ZStack`, `ViewDimensions`/`.alignmentGuide`/real `.firstTextBaseline` & `.lastTextBaseline`, zero-retry single-pass `CustomLayout`/`ViewThatFits`/`DeclarativeGrid` measurement inside `LayoutStore`, `.truncationMode` with U+2026 `…`, `.minimumScaleFactor`, `.baselineOffset`, `.safeAreaInset`/`.ignoresSafeArea`/`.containerRelativeFrame`/`.contentMargins`, read-only `.textSelection(.enabled)`, and glyph-accurate inline `StyledTextRun` / `LinkAttribute` links.
- **Phase 33 (Desktop Windowing, Unified Chrome, Cursors, & Tear-Free Live Resize):** Shipped `TitlebarStyle` (`.standard`, `.unified`, `.hiddenTitleBar`), `.windowStyle`/`.windowToolbarStyle`/`.windowMinSize`/`.windowMaxSize`/`.windowAutoOpen`, traffic-light `EnvironmentValues.safeAreaInsets`, `.windowDragRegion()` (`SDL_SetWindowHitTest`), `@Environment(\.openWindow)` runtime secondary windows, `.cursor(_:)` / `.pointerStyle(_:)` with extended resize/grab cursors, and macOS `SDL_AddEventWatch` + `CAMetalLayer.presentsWithTransaction` tear-free live resize.
- **Phase 34 (Flagship Desktop Controls & Reference Replicas):** Shipped point-constrained draggable `NavigationSplitView` (`showsHeaderBar: false`, 1 pt dividers with 8 pt hit slop and `.colResize`), portal-routed `Picker(.menu)` with backdrop dismiss and keyboard typeahead, `LabeledContent`, `FormStyle`, `ListStyle` (`.sidebar`/`.inset`/`.insetGrouped`/`.plain`), `.listRowSeparator*`/`.listRowInsets`/`.listRowBackground`, Form-adaptive `Toggle`/`Slider`/`Stepper`/`Picker`, global outset focus rings (`RenderPipeline`), auto-measured virtualized `List`, two-finger trackpad `.swipeActions`, tokenized `.searchable(text:tokens:)`, smooth `DisclosureGroup` transitions, and the two verified flagship reference apps:
  - `Examples/SerenaMail/` (`serena-mail`) — [`docs/assets/mail-mimestream.png`](../docs/assets/mail-mimestream.png) (`1280×800`)
  - `Examples/SerenaSettings/` (`serena-settings`) — [`docs/assets/settings-macos.png`](../docs/assets/settings-macos.png) (`980×720`)

