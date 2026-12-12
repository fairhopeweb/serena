# State and concurrency

Structure reactive models, scoped view updates, structured async tasks, and two-actor commits cleanly across `AppActor`, `RenderActor`, and background `@concurrent` work.

## The @AppActor and @RenderActor split

Use `@AppActor` (also called ``UIActor``) for view models and view evaluation. This actor
also isolates ``/SerenaTesting/HeadlessSession``. The runtime transfers ownership of each
noncopyable `SceneCommit` to `@RenderActor`, which samples motion and live values on a dedicated
thread before encoding and submitting frames. See <doc:Architecture> for the full handoff.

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
  let fileNames: [String]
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
        isLoading = false
        matches = []
      }
    }
    .task(id: query) {
      guard !query.isEmpty else { return }
      isLoading = true
      let results = await searchFilesOffActor(matching: query, names: fileNames)
      guard !Task.isCancelled else { return }
      isLoading = false
      matches = results
    }
  }
}
```

## Separate CPU work from blocking I/O

Serena enables `NonisolatedNonsendingByDefault`. For CPU work such as searching an in-memory
index, mark the async function `@concurrent` to run it off `AppActor` on Swift's cooperative
thread pool. Return `Sendable` results to the caller.

```swift
@concurrent
func searchFilesOffActor(matching query: String, names: [String]) async -> [String] {
  names.filter { $0.contains(query) }
}
```

`@concurrent` doesn't make a synchronous read nonblocking. Prefer asynchronous file APIs.
For a blocking system call, isolate the call on a bounded set of workers and suspend the caller.
Don't park a Swift task on a semaphore while it waits for another task to finish.

When you need continuous updates from an audio callback or background worker (such as FFT bars or drag scrubbers), write directly to ``Live`` or ``LiveBars`` rather than hopping back to `AppActor` every frame.

## Strict memory safety and portable FoundationEssentials

Serena configures Swift targets with `.strictMemorySafety()` and `.treatAllWarnings(as: .error)`. Keep platform frameworks out of portable app code and guard Foundation imports:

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
