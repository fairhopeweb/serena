# Serena — Agent & Engineering Guidelines

## Orchestration & Subagent Workflow

Serena uses a strict **Orchestrator -> Implementer -> Independent Reviewer** model so the main agent's context stays clean and every subsystem gets independent verification before landing.

### 1. Main Agent (Planner & Orchestrator)
- Plans phases, target boundaries, public contracts, and research specs (`PLAN.md`, `ARCHITECTURE.md`, `research/`).
- Owns shared wiring files (`Package.swift`, `Sources/Serena/Serena.swift`, `.github/workflows/ci.yml`) so parallel subagents never collide.
- Delegates all substantive feature implementation and independent code review to subagents rather than implementing large subsystems directly on main.
- Performs final cross-module integration verification (full-package lint, build, and test; end-to-end sample app / hardware smoke runs), commits and pushes at logical milestones, and confirms green **Linux `swift:6.4.4` CI** before marking a phase complete.

### 2. Subagent Implementers
- Assigned strictly isolated, non-overlapping directory scopes (typically `Sources/<Module>/` and `Tests/<Module>Tests/`).
- Must not edit `Package.swift`, umbrella re-exports, or sibling modules unless explicitly authorized by the orchestrator.
- Build and test using an isolated scratch path (`--scratch-path /tmp/serena-build-<agent>`) so parallel implementers never contend on `.build/`.
- Must pass `swift format lint --strict`, size limits, and targeted `Swift Testing` suites before reporting back.

### 3. Independent Subagent Reviewers
- Every implemented subsystem is audited by a fresh, **read-only** reviewer subagent (separate context from the implementer) before any phase commit.
- Audits `AGENTS.md` invariants (zero legacy Apple imports, `-strict-memory-safety`, `-warnings-as-errors`, Linux Glibc/Musl portability, size/lint budgets), algorithmic & concurrency edge cases (`NaN`/overflow/cycles/races/FFI lifetime), and missing test coverage.
- Categorizes findings strictly into **Blockers** (must fix before commit) and **Suggestions** (optional).

### 4. Fix, Verify, Close, & Ship Loop
- Feed all reviewer **Blockers** back to the owning implementer (requiring regression tests for every blocker).
- Close finished implementers and reviewers cleanly once their scope is verified.
- Clean up `/tmp/serena-build-*`, run full-package lint, build, and test, commit and push at the phase boundary, and watch GitHub Actions Linux `swift:6.4.4` CI to green.

---

## API Evolution (Pre-1.0)

Serena is pre-1.0 and has no compatibility obligations. Prefer clean architecture over stability.

- **Break APIs fully.** When a design needs to change, replace it in place and migrate every caller
  in `Sources/`, `Examples/`, and `Tests/` in the same change.
- **Leave no trace.** No versioned or suffixed names (`Foo2`, `FooV2`, `NewFoo`, `LegacyFoo`),
  no deprecated shims, typealiases, forwarding wrappers, or parallel old/new implementations.
- **Never reference what came before.** Doc comments, code comments, commit messages, docs, and
  `research/` describe only the current design: no "replaces", "previously", "2.0", "old/new",
  or migration notes.
- Delete dead code and obsolete tests outright rather than keeping them alongside the replacement.

## Toolchain & Verification

- `.swift-version` pins **Swift 6.4.4**. Run `swiftly install 6.4.4` and verify the selected
  toolchain with `swift --version` from the repository root.
- SwiftPM fetches checksum-pinned native libraries from this repository's releases.
  The default macOS build uses Metal. To test macOS WebGPU parity, run
  `SERENA_BUNDLED_WGPU=1 swift test --traits SerenaMetal,BundledWGPU,BundledSDL3,BundledAccessKit`.
  For a headless build without native downloads, run
  `SERENA_DISABLE_BUNDLED_DEPS=1 swift build --disable-default-traits --target SerenaUI`.
- After code changes, run the checks directly (CI runs the same commands as separate steps):
  - `swift format lint --strict --recursive Sources Tests Examples Plugins Macros Package.swift`
  - `swift build`
  - `swift test` (use `--filter <Suite>` for focused runs). GPU suites pass on the software
    fallback when no hardware adapter is available; set `SERENA_REQUIRE_GPU=1` to make them
    require a real GPU and fail without one (CI sets it on Lavapipe).
  - `swift build --package-path Examples` and `swift test --package-path Examples` verify the
    desktop apps and app-facing contracts without access to package-only declarations.
  - `swift test --package-path Macros` verifies the independently resolved macro package.
  - `bash scripts/build-docs.sh --strict` checks the public DocC catalog.
  - `swift run -c release serena-bench --samples 3 --check-alloc` checks steady frames.
- Linting uses only the toolchain's built-in `swift format` with the repo `.swift-format` config. Do not add SwiftLint or other third-party linters.
- Use **Swift Testing** (`import Testing`, `@Suite`, `@Test`, `#expect`) exclusively — do not add `XCTest` targets or `XCTest`-dependent test helpers.
- **CI matrix**: Automatic CI (`.github/workflows/ci.yml`) runs **Linux (`swift:6.4.4`)** and **macOS (Xcode 27 with Swift 6.4.4)** on `push`/`pull_request`. **Windows CI** is disabled on automatic runs to save CI latency and runner cost; run it on demand via `.github/workflows/windows.yml` (`gh workflow run windows.yml`) before releases or after Windows-specific changes.

## Architectural Invariants

1. **Portable Swift and explicit platform boundaries**: Prefer Swift concurrency, `Synchronization`,
   `Observation`, Swift System, and the Swift server libraries. Use `FoundationEssentials` under
   `#if canImport(FoundationEssentials)` with `Foundation` only in the fallback branch, except in
   the Linux guard in `SerenaMainLoop/MainLoopOwner.swift`, where a private Foundation import
   drives `RunLoop.main`. Keep signal handling in `CSerenaMainLoopSignals` and Win32 queue access
   in `CSerenaWindowsMainLoop`. The latter uses the pinned Swift 6.4.4 x64 Dispatch event and
   callback. Requalify its ABI, DLL digest, packaging and live message probe together before
   changing the supported Windows runtime. Restrict
   `FoundationInternationalization` to opt-in `SerenaI18n`. Keep Dispatch out of app and view code.
   Use `private` or `internal` imports under `#if canImport(Dispatch)` only at the blocking I/O
   boundary in `SerenaCore`, the headless CLI entry point in `SerenaAppTooling`, designated
   non-Apple leaf files in `SerenaMainLoop`, and designated Apple leaf targets. A serial queue
   doesn't guarantee thread affinity. Verify runtime dependencies on each desktop platform before
   widening the policy.
   Keep Apple types out of public and package signatures. Guard Apple frameworks in `SerenaMetal`
   (Metal, QuartzCore, CoreGraphics, IOSurface), `SerenaMetalInterop` (Metal, IOSurface),
   `SerenaMacWindow` (AppKit, QuartzCore), `SerenaMacShell`
   (AppKit, Carbon, Security, UniformTypeIdentifiers, UserNotifications, AudioToolbox), and opt-in
   `SerenaMacWebView` (AppKit, WebKit, Network). `ImportPolicyAuditTests` enforces import boundaries in
   `Sources/` and `Examples/`. No Objective-C sources, UIKit, CoreText, CoreAnimation, Combine,
   SwiftUI, ObjectiveC, AVFoundation, CoreMedia, or CoreVideo imports.
2. **Strict memory safety**: Every target builds with `.strictMemorySafety()` and `.treatAllWarnings(as: .error)`. Isolate all `unsafe` pointers and C FFI calls inside small leaf types marked `@safe` (and audit Linux Glibc/Musl `UnnecessaryUnsafe` parity).
3. **Zero-CoW / Zero-ARC hot paths**: Prefer `@frozen` `BitwiseCopyable` structs, `UniqueArray`, `UniqueBox`, `InlineArray`, and `Span`/`MutableSpan` in render, layout, and motion hot paths.
4. **Actor isolation** keeps Serena view state, layout, and `@Observable` commits on
   `@AppActor`. The live desktop loop automatically services `@MainActor` SDKs and stores.
   Use `await` and `Sendable` snapshots across actors. Animations, `Live<T>` sampling, and GPU
   submission stay on `@RenderActor` (`DedicatedThreadExecutor`). Transfer commits linearly via
   `~Copyable` `SceneCommit` payloads.
5. **Explicit state machines**: Modal and timed logic must use `SerenaCore.StateMachine` with `Attempt` fencing tokens and inline `Effects<Effect>`, never ad-hoc boolean/timestamp clusters.
6. **File & module hygiene**: Keep files `< 550` lines (hard cap `800`), type bodies `< 350` lines, function bodies `< 80` lines, and lines `<= 100` chars. Every C/C++ dependency lives behind a thin replaceable leaf module and a pure-Swift protocol.
7. **Prove before committing**: New runtime, ABI, GPU, or FFI assumptions get an executable proof in `Tests/SerenaSpikeTests/` (or a dedicated hardware/spike test) and a written record in `research/`.
