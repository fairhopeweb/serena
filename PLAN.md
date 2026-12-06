# Serena Development Plan

All five planned phases (**Phases 0–4**) are implemented, independently reviewed, and verified on Swift 6.4+ (macOS + Linux `swift:6.4` CI).

## Milestone Status

| Phase | Scope | Status |
|---|---|---|
| **Phase 0** — Clean-Slate Foundation & Spikes | Swift 6.4+ package, strict safety/lint baseline, `Color`, 128-bit `Live<T>`, `StateMachine`, `VirtualClock`, `SourceProvenance`, 128-byte `GPUInstance`, `@AppActor`/`@RenderActor` + `DedicatedThreadExecutor`, `SerenaSpikeTests` | **Built & Verified** |
| **Phase 1** — Headless Engine & CPU Reference Oracle | `SerenaMotion` (SoA `AnimationStore`, `MotionScene`, `ScrollPhysics`, `MotionTrace`), `SerenaLayout` (pure-Swift Flexbox/Grid/Block `LayoutStore` + `LayoutExplanation`), `SerenaRef` (64×32 tiled uber-SDF CPU rasterizer, dual-filter blur, pure-Swift PNG codec, `PixelDiff`) | **Built, Reviewed & Verified** |
| **Phase 2** — WebGPU Uber-SDF, Windfoil Text, & Two-Actor Pipeline | `SerenaGPU` (WGSL shader suite, `ShaderVariantMachine`, `GPUSpringTrack`, `StagingPool`, `LayerPlanner`, `DamagePlanner`, dynamic `WebGPUDynamicLoader` + `SerenaGPUBackend`), `SerenaText` (pure-Swift SFNT parser, `EmbeddedVectorFont`, Windfoil `OutlineCompiler`, `R8GlyphAtlas`, `HarfBuzzDynamicLoader`, BiDi, Knuth–Plass, two-tier cache), `SerenaRuntime` (`AppSession` + `RenderPipeline` end-to-end) | **Built, Reviewed & Verified** |
| **Phase 3** — Cross-Platform Shell, Swifty Reactive DSL, & A11y | `SerenaA11y` (`SemanticTree`, diffs, RFC 8259 JSON, `FocusStateMachine`, `AccessKitDynamicLoader`), `SerenaEdit` (multi-caret UTF-8 `TextEdit`, inline marks & atomic pills, undo/redo, IME, HTML codec), `SerenaHost` (`PlatformHost`, `HeadlessHost`, `SDL3`/`Wayland` probes, interaction `StateMachine`s, `MemoryClipboard`), `SerenaUI` (flat `StylePatch` `@ViewBuilder` DSL, SE-0506 `ObservedSubtree` cache, `Theme`, 1M-row `VirtualList`, `SerenaAppHost`) | **Built, Reviewed & Verified** |
| **Phase 4** — Agent-Native Superpowers, Macros, & Sample Apps | `SerenaMacrosPlugin`/`SerenaMacros` (`@SerenaKnob`, `@SerenaScene`, `#shaderABI`, `KnobRegistry`, `SceneRegistry`), `SerenaInspector` (`SwiftNIO` UDS/TCP JSON-RPC 2.0 `ServiceLifecycle` daemon + client), `SerenaTooling` (`HeadlessSession`, `CLIArgs`, `ScriptReplay`, `SerenaAppRunner`, `ContactStripComposer`, `Subprocess` 1.0 `ffmpeg` `VideoRecorder`, `HotReloadHost`), `Examples/SerenaShowcase`, `Examples/SerenaAgentWorkspace` | **Built, Reviewed & Verified** |

## Next-Horizon Engineering Work (Post-Phase 4)

- Wire live native GPU draw-command submission through `WebGPUDynamicLoader` against prebuilt Dawn / `wgpu-native` artifact bundles (alongside `SerenaRef` parity tests).
- Wire live window presentation and event pumping inside `SDL3DynamicLoader` and Linux native `wlr-layer-shell` Wayland surfaces.
- Add Windows CI (`CreateThread`/`SRWLOCK` executor backend) and Android / Wasm32 SDK build jobs.
