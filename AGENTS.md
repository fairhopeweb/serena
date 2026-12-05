# Serena — Agent & Engineering Guidelines

## Toolchain & Verification

- Toolchain: **Swift 6.4+** pinned via `.swift-version` (`6.4`) and managed by `swiftly`.
- Always run `./scripts/check.sh` after code changes (runs `swift format lint --strict`, legacy-import guard, `swift build`, and `swift test`).
- Use **Swift Testing** (`import Testing`, `@Suite`, `@Test`, `#expect`) exclusively — do not add `XCTest` targets.

## Architectural Invariants

1. **Zero legacy Apple frameworks**: Never import `AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `QuartzCore`, `Combine`, `SwiftUI`, `Dispatch`, `ObjectiveC`, or monolithic `Foundation` in core modules. Use Swift stdlib, `Synchronization`, `Observation`, `FoundationEssentials`, `swift-system`, or the Swift-on-Server ecosystem.
2. **Strict memory safety**: Every target builds with `.strictMemorySafety()` and `.treatAllWarnings(as: .error)`. Isolate all `unsafe` pointers and C FFI calls inside small leaf types marked `@safe`.
3. **Zero-CoW / Zero-ARC hot paths**: Prefer `@frozen` `BitwiseCopyable` structs, `UniqueArray`, `UniqueBox`, `InlineArray`, and `Span`/`MutableSpan` in render, layout, and motion hot paths.
4. **Two-actor discipline**: App state, layout, and `@Observable` commits stay on `@AppActor`; animations, `Live<T>` sampling, and GPU submission stay on `@RenderActor`. Transfer commits linearly via `~Copyable` payloads (`CommitBatch`).
5. **Explicit state machines**: Modal and timed logic must use `SerenaCore.StateMachine` with `Attempt` fencing tokens and inline `Effects<Effect>`, never ad-hoc boolean/timestamp clusters.
6. **File & module hygiene**: Keep source files focused (< 600 lines warning, < 800 lines max). Every C/C++ dependency lives behind a thin replaceable leaf module and a pure-Swift protocol.
7. **Prove before committing**: New runtime, ABI, or FFI assumptions get an executable proof in `Tests/SerenaSpikeTests/` and a written record in `research/`.
