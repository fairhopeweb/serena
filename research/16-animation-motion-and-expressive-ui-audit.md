# 16 — Animation, Motion, & Expressive UI Audit (Raycast & Hex Class)

**Status:** Built & Verified (Phases 35–37)  
**Baseline Audited:** Serena `ba6e9e0` (Swift 6.4+) vs. `../rune` `879c62974` (`rune-motion`, `rune-fx`, `rune-light`, `rune-mac`, `rune-text/src/icon/anim/`)  
**Scope:** `SerenaMotion`, `SerenaRuntime`, `SerenaRender`, `SerenaGPU`, `SerenaMetal`, `SerenaRef`, `SerenaUI`, `SerenaHost`  
**Goal:** Audit everything required to build **Raycast**-class command launchers and **Hex**-class 120 Hz floating voice HUDs — fluid interruptible physics, full-property render-thread motion, expressive GPU effects & physical Liquid Glass, floating non-activating panels, global hotkeys, system tray, and ProMotion display-link pacing.

---

## 1. Executive Verdict

Serena already has a **genuine architectural advantage** that neither Rune nor SwiftUI has: a dedicated `@RenderActor` OS thread (`DedicatedThreadExecutor`) with `~Copyable` linear `SceneCommit` handoff and lock-free `Live<T>` bindings that already holds **119.8 FPS with 0 dropped frames** under 25 ms app-thread stalls (`Doc 13`, `B5`).

However, auditing the actual code line-by-line reveals that **much of the expressive motion layer above `AnimationStore` is half-wired or snapping**, and **the OS overlay-panel / hotkey / tray / display-link substrate required for Raycast and Hex is largely absent**:

1. **Most visual properties snap instead of animating:** `AppSession.makeMotionTarget` hardcodes `scale: 1.0` and `rotation: 0.0`, and never sends `offset`, 4-corner `cornerRadii`, `border`, `shadow`, or `backdropBlurSigma` into `MotionScene`.
2. **Real runtime bugs in existing APIs:** `Transition.scale` double-scales (`scale^2`), `Animation.delay` / `.repeatCount` / `.repeatForever` are stored and never read, `.contentTransition(.numericText())` never animates changed digits, `matchedGeometryEffect(isSource: false)` snaps position via un-animated `visual.offset`, and asymmetric `AnyTransition` removals play the wrong direction on 1-commit lifetimes.
3. **Expressive GPU layer is stubbed:** `PrimitiveKind.effect` is parsed by `LayerPlanner` but silently discarded by both `WebGPURenderer` and `MetalRenderer`; `.glassEffect` is flat blur + 1 pt border (no refraction, Fresnel, specular rim, or `GlassEffectContainer` smooth-union morphing); `GPUSprings.swift` / `springsWGSL` are dormant and never executed.
4. **Raycast/Hex OS integration blockers:** `SDL3WindowHost` ignores `WindowConfig.transparent` and `OverlaySpec.nonActivating`/`passThroughPointer`, `MetalLayerBridge` leaves `CAMetalLayer.isOpaque = true`, `WaylandLayerShellHost+Live.swift` never binds `wl_compositor`/`zwlr_layer_shell_v1`, `LiveWindowHost` cannot resize or reposition windows, and Serena has zero global hotkeys, zero system tray / windowless daemon mode, and zero `CVDisplayLink`/`CADisplayLink` scanout pacing.

---

## 2. `SerenaMotion` & `@RenderActor` Animatable Property & Physics Audit

### 2.1 Property Animation Matrix: What Truly Animates vs. What Snaps

`AnimationStore` (`Sources/SerenaMotion/AnimationStore.swift:26-45`) declares 18 `MotionProperty` lanes, and `MotionScene.SceneTrackSlots` (`Sources/SerenaMotion/MotionScene.swift:167-182`) tracks 14 slots (`x`, `y`, `right`, `bottom`, `opacity`, `scale`, `rotation`, `cornerRadius`, `blur`, `fillR/G/B/A`, `presence`). However, `AppSession.makeMotionTarget` (`Sources/SerenaRuntime/SerenaEngine+Collect.swift:243-258`) omits or hardcodes key channels, and `RenderPipeline` reads static `visual` values for the rest:

| Property | In `SceneTrackSlots` | Wired in `makeMotionTarget` | Actual `@RenderActor` Behavior | Source Citation |
| --- | --- | --- | --- | --- |
| Layout `rect` (`x, y, right, bottom`) | Yes | Yes | Smooth per-edge spring/tween | `AnimationStore+Helpers.swift:19-70`, `SerenaEngine+Collect.swift:248` |
| `opacity` | Yes | Yes | Smooth (plus `Live<Float>` override) | `SerenaEngine+Collect.swift:249`, `RenderPipeline+Encode.swift:361-373` |
| Solid `background` (`fill`) | Yes (OKLab) | Yes | Smooth premultiplied OKLab (plus `Live<Color>`) | `AnimationStore+Helpers.swift:109-121`, `RenderPipeline+Media.swift:410` |
| `layerBlurSigma` (`.blur(radius:)`) | Yes (`blur`) | Yes | Smooth Gaussian layer blur | `SerenaEngine+Collect.swift:253`, `RenderPipeline+Transforms.swift:106,122` |
| Uniform `cornerRadius` | Yes (1 scalar) | Partial (`abs(x)`) | Smooth only when uniform; squircle sign flips snap | `SerenaEngine+Collect.swift:252`, `RenderPipeline+Visuals.swift:118-125` |
| 4-corner `cornerRadii` | No | No | Snaps immediately (`visual.cornerRadii * scale`) | `RenderPipeline+Visuals.swift:119-124` |
| `.scaleEffect(...)` (`visual.scale`) | Yes (`scale`, uniform) | **Hardcoded `1.0`** | **Snaps immediately**; only `Transition.scale` moves `presented.scale` | `SerenaEngine+Collect.swift:250`, `RenderPipeline+Transforms.swift:56-60` |
| `.rotationEffect(...)` (`visual.rotationRadians`) | Yes (`rotation`) | **Hardcoded `0.0`** | **Snaps immediately**; never animated anywhere | `SerenaEngine+Collect.swift:251`, `RenderPipeline+Transforms.swift:62-63` |
| `.offset(x:y:)` (`visual.offset`) | No (`offsetX/Y` unused) | No | **Snaps immediately** unless driven manually via `Live<SIMD2<Float>>` | `SerenaEngine+Collect.swift:246-257`, `RenderPipeline+Encode.swift:159` |
| `borderColor` & `borderWidth` | No | No | Snaps immediately | `RenderPipeline+Visuals.swift:60-61`, `RenderPipeline+Media.swift:393-394` |
| `shadowColor`, `shadowSigma`, `shadowOffset` | No | No | Snaps immediately | `RenderPipeline+Visuals.swift:84-116` |
| `backdropBlurSigma` (`.backdropBlur` / `.glassEffect`) | No | No | Snaps immediately | `RenderPipeline+Encode.swift:415-436` |
| `gradient` (`NodeGradient` stops/angles) | No | No | Snaps immediately | `RenderPipeline+Gradients.swift:66-132`, `RenderPipeline+Media.swift:396-408` |
| `text` foreground color / font size | No | No | Snaps immediately (baked on `@AppActor`) | `SerenaEngine+Media.swift:425-439`, `RenderPipeline+Media.swift:451-481` |
| `clipShapePrimitives` / `canvasPrimitives` / `Path` | No | No | Snaps immediately; no shape/path morphing | `RenderPipeline+Canvas.swift:161-250`, `PathTessellator.swift:16-37` |

**Verified Rendering Bug — Double-Scaling on `presented.scale` (`scale^2`):**
When `presented.scale != 1.0` (e.g., `AnyTransition.scale`), `RenderPipeline.resolvedPresentedRect` (`Sources/SerenaRuntime/RenderPipeline+Scroll.swift:193-201`) scales `rect` around `(0.5, 0.5)`, and **then** `RenderPipeline.resolveNodeTransform` (`Sources/SerenaRuntime/RenderPipeline+Transforms.swift:56-60`) multiplies `visual.scale` by `presented.scale` a **second time** inside a GPU transform layer (`beginLayerIfNeeded`, `RenderPipeline+Transforms.swift:113-131`). The node's box scales by `presented.scale^2` while children/text scale by `presented.scale`, and any custom `.scale(scale:anchor:)` anchor (`Transitions.swift:204-206`) is corrupted by the first center-anchored pass.

### 2.2 Interruptibility, Velocity Handoff, & Curves

- **What works cleanly:** Closed-form underdamped/critically-damped/overdamped `Spring` (`Sources/SerenaMotion/Spring.swift:64-126`), retargeting with preserved `(value, velocity)` (`AnimationStore+Internal.swift:80-81`), cubic velocity-carry on tweens (`TrackSegment.swift:118-124, 207-214`), and reviving `.exiting` nodes mid-exit (`MotionScene+Internal.swift:98-108`).
- **Critical missing pieces for interactive feel:**
  1. **No gesture-to-spring velocity handoff:** `AnimationStore.animate` accepts `initialVelocity: Double?` (`AnimationStore.swift:187`), but `SceneTargetNode` (`MotionScene.swift:91-101`) has no `initialVelocity` field and `MotionScene.updateExisting` (`MotionScene+Internal.swift:113-149`) never passes it. Worse, `DragGesture.Value` (`Sources/SerenaUI/Gestures.swift:109-131`) does not expose a public `velocity` property, and `DragGestureRecognizer` (`Gestures+Recognizers.swift:297-301, 345`) uses an unsmoothed 1-frame finite difference (`delta / max(dt, 1/120)`) instead of a least-squares ring-buffer `VelocityTracker`.
  2. **Single curve per node:** `SceneTargetNode` carries one `layoutCurve: MotionCurve` (`MotionScene.swift:101`) across all properties — no per-property curves, no `width_leads` X/Y split, no `Blend::Additive` or `Blend::Proportional` (CSS reversing shortening).
  3. **Dormant GPU spring shaders:** `GPUSprings.swift` (`Sources/SerenaGPU/GPUSprings.swift:20, 328`) and `ShadersWGSL.springsWGSL` (`ShadersWGSL+Passes.swift:216-307`) exist solely for ABI validation; neither `SerenaGPU` nor `SerenaMetal` ever binds `spring_nodes`/`spring_ids`, `RenderPipeline.gpuSpringsActive` defaults to `false` (`SerenaEngine+RenderSide.swift:64`) with 0 callers of `setGPUSpringsActive(_:)`, and `GlobalsUniform.splitTime` is always `.zero`. (Notably, `../rune` also evaluates motion strictly on CPU and removed GPU spring vertex paths.)

### 2.3 Dead Modifiers, Missing Completion Callbacks, & Higher-Level Animators

| API / Capability | Status in `SerenaUI` | Root Cause & Citation |
| --- | --- | --- |
| `Animation.speed(_:)` | Working | Scales `duration` / `decay.rate` (`AnimationsAndTransitions.swift:133-147`) |
| `Animation.delay(_:)` | **Dead no-op** | `delaySeconds` written (`AnimationsAndTransitions.swift:13, 28, 105`), never read anywhere; `SceneTargetNode` lacks `delay` |
| `Animation.repeatCount(_:autoreverses:)` | **Dead no-op** | `repeatCountValue` / `autoreverses` never read anywhere (`AnimationsAndTransitions.swift:15, 17, 30-32, 118-120`) |
| `Animation.repeatForever(autoreverses:)` | **Dead no-op** | `isRepeatingForever` never read anywhere (`AnimationsAndTransitions.swift:16, 31, 127`); `ProgressView` had to hand-roll a 60 Hz `Task.sleep(16ms)` loop (`Controls+ProgressView.swift:351-389`) |
| `withAnimation(_:completion:)` | **Missing** | `withAnimation` (`AnimationsAndTransitions.swift:186-194`) has no `completion:` or `AnimationCompletionCriteria`; `MotionScene.reconcileSettledPresence` calls `store.clearSettledEvents()` (`MotionScene+Internal.swift:236`) without forwarding completions to `@AppActor` |
| `PhaseAnimator`, `KeyframeAnimator`, `Animatable` | **Missing** | `0` matches across `Sources/` |
| `TimelineView` 120 Hz pacing | **60 Hz `@AppActor` sleep** | `AnimationTimelineSchedule` hardcodes `1.0 / 60.0` (`TimelineView.swift:137`), sleeps via `Task.sleep` (`TimelineView.swift:492`), mutates `@State` to trigger full `@AppActor` re-lower + layout + `SceneCommit` every tick, unsynchronized with display VSync |

---

## 3. `SerenaUI` Transitions, `matchedGeometryEffect`, Glass, & Shaders Audit

1. **`withAnimation` cannot control exit curves & built-in presentations snap:**
   - When `withAnimation(.easeOut(duration: 0.4)) { show = false }` or `withAnimation(nil) { show = false }` removes a view, the removed node is absent from the lowered tree, so `AnimationTransactionApplier.stamp` (`AnimationsAndTransitions.swift:308-373`) never visits it; `MotionScene.scheduleMissingExits` (`MotionScene+Internal.swift:158-167`) plays whatever stale `exitCurve` was previously attached.
   - `SheetModifierView` (`Presentations+Sheet.swift:150-226`), `NavigationStack` (`NavigationStack.swift`), popovers, dialogs, and menus attach **zero `.transition(...)`** — every system presentation snaps instantaneously.
2. **`.contentTransition(.numericText())` & `.interpolate` do not animate in-place updates:**
   - `Text.applyContentTransitionIfNeeded` (`Sources/SerenaUI/Primitives+Content.swift:222-288`) attaches `Transition(opacity: 0, offset: (0, ±8))` onto the **same** `NodeID` (`line 199`). Because `nodeID` does not change when `"41"` becomes `"42"`, `MotionScene` routes to `updateExisting` (`MotionScene+Internal.swift:85-150`), where `.presence` remains `1.0` and `merged.transition` never runs. Text glyphs and colors are also baked on `@AppActor` (`SerenaEngine+Media.swift:425-439`), so `.interpolate` snaps too.
3. **`.matchedGeometryEffect` snaps in follower mode & breaks across containers:**
   - **Follower mode (`isSource: false`, `NamespaceAndMatchedGeometry.swift:146-182, 209-252` — essential for Raycast's floating row-selection pill):** Writes `(dx, dy)` to `nodes[0].descriptor.visual.offset` (line 179), which `MotionScene` **never animates** — so position jumps instantaneously while only size animates, with a 1-frame geometry-retry lag (`tracker.markRootDirty()`, line 250).
   - **Hero swap (`isSource: true`, lines 138-145):** Rejects simultaneously mounted pairs (`claimedMatchedSourceKeys.insert`, line 139), immediately re-parents into the target's clip/scroll context on frame 1 (no `Travel::Screen` root-space travel), and drops old child subtrees without crossfade.
4. **Five concrete `AnyTransition` defects (`Sources/SerenaUI/Transitions.swift:10-210`):**
   - Asymmetric removal breaks on 1-commit lifetimes or cached `ObservedSubtree`s (`Transitions.swift:189-201`: `.slide` exits to `.leading` instead of `.trailing` unless re-lowered while mounted).
   - `.move(edge:)` falls back to full `viewport` width/height on mount (`Transitions.swift:177`), sliding a 40 pt toast in from 800 pt offscreen, while removal uses `prevRect` (40 pt).
   - `.scale(scale:anchor:)` suffers the `scale^2` double-scale & anchor-corruption bug above.
   - `SerenaMotion.Transition.blur` (`MotionScene.swift:32`) is never exposed in `AnyTransition` (no `.blurReplace` or soft-edge reveal wipe).
5. **`.glassEffect` & `GlassEffectContainer` (`Sources/SerenaUI/MaterialsAndGlass.swift:10-363`):**
   - `Material` and `.glassEffect` lower strictly to flat dual-filter `backdropBlurSigma` + semi-transparent tint + 1 pt solid white-alpha `borderColor` + static drop shadow (`MaterialsAndGlass.swift:262-325`). `Glass.isInteractive` only bumps static border alpha (`0.22 -> 0.30` dark / `0.55 -> 0.68` light, lines 272-273).
   - `GlassEffectContainer` (`lines 145-201`) is a `display: .flex` column with `layerIsolation = true`; `glassContainerSpacing` (lines 181-185) is never read anywhere — zero smooth-union metaball blending, Snell refraction, Fresnel rim, or chromatic dispersion.
   - Blurs only intra-window content; zero behind-window desktop vibrancy (`NSVisualEffectView`/`NSGlassEffectView`/Win11 Acrylic).
6. **`Canvas`, Custom GPU Shaders, & Static Icons:**
   - `GraphicsContext.Shading` (`CanvasView.swift:13-30`) supports only solid `Color` (no gradients/shaders/images); `FillStyle` is ignored (`CanvasView.swift:69: _ = style`); `Canvas.renderer` runs strictly on `@AppActor` (`CanvasView.swift:311`), forcing full commits at 120 Hz for audio waveforms.
   - `PrimitiveKind.effect` (`12`, `GPUInstance.swift:20`) is parsed by `LayerPlanner` (`LayerPlanner+Parsing.swift:169-172`) but skipped by both GPU renderers (`WebGPURenderer+Layers.swift:348`, `MetalRenderer+Layers.swift:344`). Zero public `ShaderEffect` / `LayerEffect` / `MeshGradient` API.
   - `Live<T>` only binds `liveBackground`, `liveOpacity`, `liveOffset` (`RetainedNode.swift:60-62`); `LiveText` (`SerenaCore/Live.swift:251`) has 0 callers; no `liveScale`, `liveRotation`, `liveSize`, or `LiveUniforms`.
   - `SymbolIcon` (`Symbols.swift`) supports static SVG rasterization only (no SMIL animated vector icons).

---

## 4. Benchmark Comparison: What `../rune` Built vs. Serena

| Domain | `../rune` (`879c62974`) Implementation | Serena (`ba6e9e0`) Status | Gap |
| --- | --- | --- | --- |
| Generic `Animatable` & properties | `Animatable` trait (`MAX_LANES = 16`): `f32`, `Vec2`, `Rect`, OKLab `Color`, 4-corner `Corners`, soft-mask `Sides`, `Transform`, `Blur`, `Prop::custom` (`rune-motion/src/value.rs:7-120`, `props.rs:114-160`) | Fixed 18-case enum; `MotionScene` omits `scale`, `rotation`, `offset`, 4-corner `radii`, `border`, `shadow`, `backdropBlur`, `gradient` | Critical |
| Blending, velocity handoff, completions | `Blend::Merge`/`Additive`/`Proportional`, `Velocity::Inherit`/`Zero`/`Uniform`, `.delay()`, `.completion(token)` -> `MotionEvent::Completed`, 20-sample least-squares `VelocityTracker` (100 ms window, 40 ms stop-gap), `AnimationStore::release` (`rune-motion/src/curve.rs:8-154`, `gesture.rs:48-126`) | `delay` / `repeat*` dead; no `completion:`; no `VelocityTracker`; no gesture->spring velocity handoff; no additive/proportional blend | Critical |
| Loops, keyframes, choreography | `LoopSpec`/`LoopTrack` (`.fps(hz)` pacing), `Keyframes<T>` (`Linear`/`Spring`/Catmull-Rom `Cubic`/`Move`), `Choreography` cues (`started`/`arrived`/`settled`), `Stagger`, `PhaseAnimator` (`rune-motion/src/looping.rs`, `keyframes.rs`, `choreo.rs`) | Missing | High |
| Transitions & Matched Geometry | `offset_fraction`, `blur_replace`, feathered `Reveal`, stroke `draw`, `LayoutAnim::width_leads` (0.78× X), `Scene::match_geometry*` with `Travel::Screen` & velocity `Handover` (`rune-motion/src/transition.rs`, `scene/travel.rs`) | Follower snaps position; asymmetric 1-commit bug; viewport-fallback `.move`; `scale^2` bug; no `Travel::Screen` | Critical |
| Custom GPU Effects (`rune-fx`) | `EffectSite` compositor hook (`EffectPhase::Backdrop` + `Draw`, `rune/src/compose.rs:21-35`); 10 GPU effects (`Glow`, `Pulse`, `Electric`, `Fire`, `Distort`/`Lens`, `MotionBlur`, `Shimmer`, `Sparkles`, `Aurora`, `Grain`), 11 procedural fills (`LiquidMetal`, `MeshGradient`, `Dither`, `GrainGradient`, `FlutedGlass`, `Metaballs`, `Swirl`, `Voronoi`, `Waves`, `Halftone`, `Plastic`), `Phase`, `Heat`, `OneShots<T>`, W3C blend modes (`rune-fx/src/lib.rs:128-380`, `fill.rs:14-140`) | `PrimitiveKind.effect` discarded by Metal & WebGPU renderers; zero custom shader or procedural fill API | High |
| Real-time Lighting & Physical Liquid Glass (`rune-light`) | Tile-culled 3D slab SDF `LightRenderer` (soft penumbra, GGX specular, 5-cascade 2D radiance cascades GI) + physical `GlassRenderer` (Snell refraction, exact Fresnel, TIR, Beer-Lambert absorption, 8-wavelength Cauchy dispersion, 13-tap prefiltered frost pyramid, `smin` smooth-union morphing) (`rune-light/src/glass.rs:28-155`, `shaders/glass.wgsl:1-88`) | Flat blur + 1 pt border + static shadow (`MaterialsAndGlass.swift:262-325`); `GlassEffectContainer` spacing unused | High |
| Animated SVG Icons (`rune-text/src/icon/anim/`) | Bounded monochrome SMIL compiler (`MAX_SVG_BYTES=32KB`, `MAX_ANIMATIONS=16`) + double-buffered glyph-atlas cache with forward pixel-change probing (`AnimState::Moving`/`WaitingUntil`/`Finished`) (`icon/anim/mod.rs:1-85`) | Static SVG symbols only | Medium |
| Floating Overlays, `NSPanel`, Wayland, Win32, & Behind-Window Materials | macOS `OverlayPanel(NSPanel)` (`NonactivatingPanel`, multi-Space/fullscreen `collectionBehavior`, levels 25–27, regional click-through, atomic `setFrame_display`, behind-window `NSGlassEffectView`/`NSVisualEffectView`); live `zwlr_layer_shell_v1` + XWayland OR; Win32 `WS_EX_NOACTIVATE`/`WS_EX_TRANSPARENT` + DirectComposition + Acrylic; `ContentSizing::Fit`/`FitHeight`; `rune-mac` autosave & quiet relaunch (`rune/src/overlay.rs`, `platform/macos.rs:360-480`, `platform/layer_shell.rs`, `system_material/mod.rs`) | `SDL3WindowHost` ignores `transparent`/`nonActivating`/`passThroughPointer`; `CAMetalLayer.isOpaque = true`; `WaylandLayerShellHost+Live.swift:75-87` never binds globals; `LiveWindowHost` lacks resize/reposition/show/hide/click-through | Critical (Blocker) |
| Global Shortcuts & System Tray | Cross-platform `shortcuts` (`RegisterEventHotKey` + symbolic conflict probe, `RegisterHotKey`, XDG GlobalShortcuts + X11 grab) with `HoldState` hold-to-talk & modifier double-press; cross-platform `Tray` (`NSStatusItem`, SNI + D-BusMenu, `Shell_NotifyIcon`) + `.windowless()` daemon mode (`rune/src/shortcuts/`, `tray.rs`, `app/run.rs:29`) | Zero global shortcuts, zero hold-to-talk / modifier double-press, zero tray / `MenuBarExtra`, zero windowless daemon (`DesktopWindowLoop.swift:355` exits when `slots.isEmpty`) | Critical (Blocker) |
| Display Refresh Pacing | `CVDisplayLink` + `CADisplayLink` `PromotionHint`, lock-free seqlock `(target, fired_at)` scanout timestamps, 150 ms `Coasting`, Low Power Mode / thermal throttling, steered vs `ambient_fps` (`platform/display_link.rs`, `app/pacing.rs`) | No `CVDisplayLink`/`CADisplayLink`; samples at `clock.now`; non-FIFO uses `Task.sleep(8ms)` (`DesktopWindowLoop+Workers.swift:240-250`); `TimelineView` sleeps at 60 Hz | High |

---

## 5. Flagship App Blueprint Walkthroughs

### 5.1 Building **Raycast** (Floating Command Launcher)
1. **Menu-bar daemon + global `Cmd+Space` hotkey:** Blocked — `DesktopWindowLoop` exits with 0 windows (`DesktopWindowLoop.swift:355`), no `MenuBarExtra`/`NSStatusItem`, no global hotkey API.
2. **Instant translucent floating panel over fullscreen apps without stealing Spaces:** Blocked — `WindowConfig.transparent` and `OverlaySpec.nonActivating` are ignored (`SDL3WindowHost+Surface.swift:184-212`), `CAMetalLayer.isOpaque = true` (`MetalEncoder.swift:61-67`), no `NSPanel(.nonactivatingPanel)` or behind-window `NSVisualEffectView`/`NSGlassEffectView`.
3. **Smooth zero-flicker window height growth as results stream in:** Blocked — `LiveWindowHost` (`LiveWindowHost.swift:58-75`) has no `setFrame`/`setSize`/`ContentSizing::FitHeight` or atomic frame+swapchain transaction.
4. **120 Hz springy selection pill + smooth sub-views & result filtering:** Broken — `matchedGeometryEffect(isSource: false)` snaps position (`NamespaceAndMatchedGeometry.swift:179`), `NavigationStack`/`.popover`/`.sheet` have no transitions, `.slide` removal fails on 1-commit rows, and `.scaleEffect`/border/shadow hover states snap.

### 5.2 Building **Hex** (Floating Voice-to-Text Pill HUD)
1. **Global hold-to-talk (`Fn`/Right-Option or double-tap `Option`) while typing in any app:** Blocked — no global shortcut / modifier-hold / left-vs-right modifier / `Fn` listener (`HostEvents.swift:26-39`).
2. **Transparent click-through non-activating pill floating above fullscreen apps:** Blocked — `OverlaySpec.floatingHUD` (`HostEvents.swift:417-424`) is purely data on SDL3; regional click-through, `NSPanel`, live `zwlr_layer_shell_v1`, and Win32 DirectComposition are unimplemented.
3. **120 Hz audio-reactive waveform bars + pulsing recording aura + morphing Liquid Glass pill + rolling timer:** Broken/Blocked — `Live<T>` has no `liveScale`/`liveSize`/render-thread uniform buffer (forcing 120 Hz `@AppActor` commits, while `TimelineView` is 60 Hz `Task.sleep`); `.repeatForever` and `.delay` are dead; `.contentTransition(.numericText())` never animates digits (`00:01 -> 00:02`); `.glassEffect` lacks refraction/smooth-union; `PrimitiveKind.effect` is discarded by both GPU backends.
4. **True 120 Hz ProMotion scanout pacing:** Blocked — no `CVDisplayLink`/`CADisplayLink` target scanout prediction.

---

## 6. Prioritized Engineering Roadmap (Proposed Phases 33–35)

### Phase A — Complete `@RenderActor` Motion Engine & Fix Broken Semantics
- **Targets:** `SerenaMotion`, `SerenaRuntime`, `SerenaUI`
- Wire `scale: SIMD2<Float>`, `rotationRadians`, `offset: SIMD2<Float>`, 4-corner `cornerRadii`, `borderColor`/`borderWidth`, `shadow*`, and `backdropBlurSigma` into `SceneTargetNode` & `MotionScene`; fix the `presented.scale^2` double-scaling bug (`RenderPipeline+Scroll.swift:193-201`).
- Wire `delay`, `repeatCount`, `repeatForever`, `autoreverses`, `initialVelocity`, `Blend` (`merge`/`additive`/`proportional`), and `withAnimation(_:completion:)` end-to-end; add 20-sample least-squares `VelocityTracker` + `DragGesture.Value.velocity` + gesture-to-spring release handoff; add `PhaseAnimator`, `KeyframeAnimator`, `LoopTrack`, and `Stagger`.
- Split `Transition` into explicit `enter` / `exit` endpoints with node-relative `offsetFraction`, `.blurReplace`, and soft-edge `reveal`; stamp active transaction exit curves on removed nodes; fix `matchedGeometryEffect(isSource: false)` via animated `offset` + `Travel::Screen`; add default transitions to `.sheet`, `.popover`, and `NavigationStack`; implement true per-digit `.contentTransition(.numericText())` on `@RenderActor`.
- Delete dormant `GPUSprings.swift` / `springsWGSL` / `gpuSpringsActive` (matching CPU render-thread architecture cleanly under Pre-1.0 rules).
- **Exit Gate:** `MotionTrace` C¹ velocity-continuity proofs across every animated property + `Transition.scale(0.5, anchor: .topLeading)` exact `0.5×` golden + per-digit `.numericText()` frame-sequence test + `0` steady-frame allocations.

### Phase B — Floating Overlays, Native Panels, Global Hotkeys, System Tray, & 120 Hz DisplayLink
- **Targets:** `SerenaHost`, `SerenaMetal`, `SerenaGPU`, `SerenaUI`
- Wire transparent swapchains (`SDL_WINDOW_TRANSPARENT`, `CAMetalLayer.isOpaque = false`, WebGPU premultiplied alpha).
- Implement cross-platform `OverlayPanel` (`CSerenaMacPanel` thin leaf for non-activating `NSPanel` + multi-Space/fullscreen + regional click-through + atomic `setFrame:display:false` + behind-window `NSVisualEffectView`/`NSGlassEffectView`; complete `WaylandLayerShellHost+Live.swift` real `wl_registry`/`zwlr_layer_shell_v1`/`wl_region` binding + X11 OR; Win32 `WS_EX_NOACTIVATE`/`WS_EX_TRANSPARENT`/DirectComposition), plus `LiveWindowHost` frame/visibility/click-through controls and `ContentSizing` (`.fit`, `.fitHeight`).
- Add `GlobalShortcutCenter` (including `HoldState` hold-to-talk & modifier double-press), `MenuBarExtra` / `SystemTray` (`NSStatusItem`, SNI, `Shell_NotifyIconW`), and windowless daemon mode in `DesktopWindowLoop`.
- Add `DisplayLinkPacer` (`CVDisplayLink` + `CADisplayLink` ProMotion hint + scanout timestamp prediction + `Coasting` + Low Power Mode / thermal throttling) driving `@RenderActor` and `TimelineView`.
- **Exit Gate:** Transparent non-activating panel renders over fullscreen spaces without focus steal; regional click-through + hold-to-talk + tray-only daemon + atomic zero-flicker resize + 120 Hz ProMotion scanout pacing verified on hardware.

### Phase C — Expressive GPU Effects, Physical Liquid Glass, High-Frequency `Live<T>`, & Animated Icons
- **Targets:** `SerenaCore`, `SerenaRuntime`, `SerenaGPU`, `SerenaMetal`, `SerenaUI`, `SerenaImage`
- Wire `PrimitiveKind.effect` (`EffectSite` with backdrop + draw phases) cleanly across both `MetalRenderer` and `WebGPURenderer` with a public `ShaderEffect` / `LayerEffect` API.
- Implement dual-backend (MSL + WGSL) `MeshGradient`, `Glow`, `Pulse`, `Grain`/`Shimmer`, and physical `LiquidGlass` (Snell refraction, Fresnel rim, Cauchy dispersion, 13-tap prefiltered frost pyramid, pointer-reactive specular, and `GlassEffectContainer` `smin` smooth-union morphing).
- Extend `NodeVisual` with `liveScale`, `liveRotation`, `liveCornerRadii`, `liveBlur`, and atomic `LiveUniforms` / `LiveBars` (plus wire or delete unused `LiveText`) so Hex's 120 Hz audio waveform runs with `0` `@AppActor` commits; add bounded monochrome SMIL animated SVG icons.
- **Exit Gate:** Dual-backend visual golden tests (`Metal` + `WebGPU` + `SerenaRef` fallback) + live Hex voice-pill prototype holding 120 Hz with `0` `@AppActor` commits/sec and `< 2.0 ms` GPU frame time + Raycast command-palette prototype summoning in `< 16 ms`.

---

## 7. Implementation Verification Summary (Phases 35–37)

- **Phase 35 (`SerenaMotion`, `SerenaRuntime`, & `SerenaUI` Expressive Motion Engine):** Wired full animatable property lanes (`scale: SIMD2<Float>`, `rotationRadians`, `offset: SIMD2<Float>`, 4-corner `cornerRadii`, `borderColor`/`borderWidth`, `shadow*`, `backdropBlurSigma`) into `MotionScene` with exact `Transition.scale` anchor math, `delay`/`repeatCount`/`repeatForever`/`autoreverses`/`initialVelocity`, `MotionBlend` (`.merge`/`.additive`/`.proportional`), `withAnimation(_:completion:)`, 20-sample least-squares `VelocityTracker` + `DragGesture.Value.velocity` spring release handoff, `PhaseAnimator`, `KeyframeAnimator`, `LoopTrack`, `Stagger`, explicit enter/exit `AnyTransition` (`.offsetFraction`, `.blurReplace`, `.reveal`), same-commit animated `matchedGeometryEffect(isSource: false)` + `.screen` travel, default presentation transitions (`.sheet`/`.popover`/`NavigationStack`), and per-digit `@RenderActor` `.contentTransition(.numericText())`.
- **Phase 36 (Floating Overlays, Global Hotkeys, System Tray, & 120 Hz DisplayLink):** Shipped transparent swapchains across Metal (`CAMetalLayer.isOpaque = false`), WebGPU, and SDL3, cross-platform `OverlayPanel` (`CSerenaMacDesktop` non-activating `NSPanel`, multi-Space/fullscreen behavior, behind-window `NSVisualEffectView`/`NSGlassEffectView`, regional click-through, atomic `setFrame`, live Wayland `zwlr_layer_shell_v1`, Win32 `WS_EX_NOACTIVATE`/`WS_EX_TRANSPARENT`), `ContentSizing` (`.fit`/`.fitHeight`/`.fitWidth`), `GlobalShortcutCenter` + `Attempt`-fenced `GlobalShortcutHoldMachine` (chord hold-to-talk, side-specific modifier hold, double-tap), `MenuBarExtra` / `SystemTray` + zero-CPU `.daemonMode(true)` in `DesktopWindowLoop`, and `DisplayLinkPacer` (`CVDisplayLink` / `CADisplayLink` ProMotion 120 Hz scanout prediction + `TimelineView` cadence).
- **Phase 37 (Expressive GPU Effects, Physical Liquid Glass, Zero-Commit `LiveBars`, SMIL Icons, & Flagship Prototypes):** Wired 256-byte `GPUEffectPayload` (`PrimitiveKind.effect`) across `SerenaMetal` (MSL), `SerenaGPU` (WGSL), and `SerenaRef` (`maxChannelDelta <= 2`) delivering `MeshGradient`, `.glowEffect` (`.soft`/`.neon`/`.aura`), `.pulseEffect` (`.radar`/`.breathe`/`.ripple`), `.shimmerEffect`, `.grainEffect`, custom `.shaderEffect`/`.layerEffect` (`EffectRegistry`), and physical `LiquidGlass` (Snell bevel refraction, Cauchy dispersion, Fresnel specular, pointer-reactive highlights, and `GlassEffectContainer` polynomial `smin` smooth-union morphing). Added `liveScale`, `liveRotation`, `liveCornerRadii`, `liveBlur`, `LiveUniforms`, `LiveBars`/`LiveWaveformView`, and bounded monochrome SMIL `AnimatedSymbolView` (`.spinner`, `.pulseRing`, `.waveformPulse`), verified end-to-end by `Phase37RaycastHexTests` (`0` `@AppActor` commits across 120 Hz audio frames, `< 2.0 ms` Metal GPU frame time, `< 16 ms` prewarmed panel summon) and two flagship reference apps:
  - `Examples/SerenaLauncher/` (`serena-launcher`) — [`docs/assets/launcher-raycast.png`](../docs/assets/launcher-raycast.png) (`1080×700`)
  - `Examples/SerenaVoiceHUD/` (`serena-voice-hud`) — [`docs/assets/voice-hud-hex.png`](../docs/assets/voice-hud-hex.png) (`960×540`)

