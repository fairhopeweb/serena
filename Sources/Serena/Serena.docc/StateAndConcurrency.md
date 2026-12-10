# State and concurrency

Structure reactive models, scoped view updates, structured async tasks, and two-actor commits cleanly across ``AppActor``, ``RenderActor``, and background `@concurrent` work.

## The @AppActor and @RenderActor split

Serena runs application logic and rendering on separate actors so layout or state mutations never stall animations or inertial scrolling:

- **``AppActor`` (aliased ``UIActor``)**: Isolates `@Observable` view models, view lowering, ``LayoutStore``, ``SemanticTree``, ``FocusStateMachine``, and ``/SerenaTooling/HeadlessSession``.
- **``RenderActor``**: Executes on a dedicated OS thread owned by ``DedicatedThreadExecutor``. Samples ``MotionScene`` springs, ``LoopTrack`` loops, ``ScrollPhysics``, and lock-free ``Live`` / ``LiveBars`` slots, encodes `GPUInstance` buffers, and submits one GPU command buffer per frame.
- **Linear handoff**: ``AppActor`` hands committed state to ``RenderActor`` by transferring ownership of a noncopyable ``SceneCommit`` (`consuming SceneCommit: ~Copyable, Sendable`), eliminating shared mutable references and lock contention.

## Modeling state with @Observable and ObservedSubtree

Annotate observable view models with `@AppActor @Observable` and own them with lazy ``State``, pass them with ``Bindable`` when child views need `$model.property` bindings, or inject them via `.environment(model)` and `@Environment(Model.self)`:

```swift
import Observation
import Serena

@AppActor
@Observable
final class DocumentModel {
  var title: String = "Untitled"
  var bodyText: String = ""
  var wordCount: Int = 0
}

struct EditorHeader: View {
  @Bindable var document: DocumentModel

  var body: some View {
    ObservedSubtree {
      HStack(spacing: 12) {
        TextField("Title", text: $document.title)
          .id("document-title")
        Text("\(document.wordCount) words")
          .foregroundStyle(.secondary)
          .id("word-count")
      }
    }
  }
}
```

Wrapping independent regions in ``ObservedSubtree`` scopes SE-0506 `Observation` tracking so edits inside `bodyText` do not re-lower unrelated sidebars or toolbars.

## Structured lifecycle: .task(id:) and .onChange(of:)

Use `.task(id:)` to tie async work to view mount state and input keys. Serena starts the task when the view mounts, cancels and restarts it whenever `id` changes, and cancels it automatically when the view unmounts or the host shuts down:

```swift
struct RepositorySearchView: View {
  @State private var query = ""
  @State private var matches: [String] = []
  @State private var isLoading = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField("Filter files...", text: $query)
        .id("repo-search-field")
      if isLoading {
        ProgressView()
      }
      ForEach(matches, id: \.self) { path in
        Text(path)
      }
    }
    .onChange(of: query) { _, newValue in
      if newValue.isEmpty {
        matches = []
      }
    }
    .task(id: query) {
      guard !query.isEmpty else { return }
      isLoading = true
      defer { isLoading = false }
      let results = await searchFilesOffActor(matching: query)
      guard !Task.isCancelled else { return }
      matches = results
    }
  }
}
```

## Offloading CPU and I/O with @concurrent

Serena builds with `NonisolatedNonsendingByDefault` enabled across all modules. Mark CPU-intensive parsing, image decoding, indexing, or file I/O functions `@concurrent` so they explicitly hop off ``AppActor`` onto the Swift cooperative thread pool and return `Sendable` results:

```swift
@concurrent
func searchFilesOffActor(matching query: String) async -> [String] {
  // Runs on the concurrent executor, never blocking @AppActor or @RenderActor.
  await FileIndex.shared.search(query)
}
```

When you need continuous 120 Hz updates from an audio callback or background worker (such as FFT bars or drag scrubbers), write directly to ``Live`` or ``LiveBars`` rather than hopping back to ``AppActor`` every frame.

## Strict memory safety and portable FoundationEssentials

Every Serena target compiles with `.strictMemorySafety()` and `.treatAllWarnings(as: .error)`. Keep user code free of legacy Apple frameworks and guard foundation imports so the same target links pure-Swift `FoundationEssentials` on Linux and Windows:

```swift
#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif
```

## See also

- <doc:Architecture>
- <doc:AnimationsAndGestures>
- <doc:TestingAndVerification>
