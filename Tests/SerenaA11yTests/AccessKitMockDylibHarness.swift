#if os(macOS) || os(Linux)
  import Synchronization
  import Testing

  #if canImport(Darwin)
    private import Darwin
  #elseif canImport(Glibc)
    private import Glibc
  #elseif canImport(Musl)
    private import Musl
  #endif

  @safe
  internal enum MockDylibHarness {
    private static let counter = Atomic<UInt64>(0)

    static var sharedLibraryExtension: String {
      #if os(macOS)
        return "dylib"
      #else
        return "so"
      #endif
    }

    static func buildMockDylib(
      tag: String,
      includeQueuedRaise: Bool
    ) throws -> (dylibPath: String, logPath: String, sourcePath: String) {
      let id = counter.wrappingAdd(1, ordering: .relaxed).newValue
      let pid = getpid()
      let prefix = "/tmp/serena_ak_mock_\(tag)_\(pid)_\(id)"
      let sourcePath = "\(prefix).c"
      let dylibPath = "\(prefix).\(sharedLibraryExtension)"
      let logPath = "\(prefix).log"
      let source = mockCSource(logPath: logPath, includeQueuedRaise: includeQueuedRaise)
      try writeFile(path: sourcePath, content: source)

      let exitCode = compileSharedLibrary(dylibPath: dylibPath, sourcePath: sourcePath)
      #expect(exitCode == 0, "Failed to compile mock AccessKit dylib")
      return (dylibPath, logPath, sourcePath)
    }

    private static func compileSharedLibrary(dylibPath: String, sourcePath: String) -> Int32 {
      var lastStatus: Int32 = -1
      for compiler in ["clang", "cc"] {
        let status = runCompiler(
          executable: compiler,
          args: [compiler, "-shared", "-fPIC", "-O1", "-o", dylibPath, sourcePath]
        )
        if status == 0 {
          return 0
        }
        lastStatus = status
      }
      return lastStatus
    }

    static func cleanup(paths: [String]) {
      for path in paths {
        _ = path.withCString { unsafe unlink($0) }
      }
    }

    static func readTextFile(path: String) -> String {
      let fd = path.withCString { unsafe open($0, O_RDONLY) }
      guard fd >= 0 else { return "" }
      defer { _ = close(fd) }
      var bytes: [UInt8] = []
      var chunk = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = chunk.withUnsafeMutableBytes { raw -> Int in
          guard let base = raw.baseAddress else { return 0 }
          return unsafe read(fd, base, raw.count)
        }
        if count <= 0 { break }
        bytes.append(contentsOf: chunk[0..<count])
      }
      return String(decoding: bytes, as: UTF8.self)
    }

    private static func writeFile(path: String, content: String) throws {
      let fd = path.withCString {
        unsafe open($0, O_WRONLY | O_CREAT | O_TRUNC, mode_t(0o644))
      }
      precondition(fd >= 0, "Failed to create mock C source at \(path)")
      defer { _ = close(fd) }
      let bytes = Array(content.utf8)
      bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var written = 0
        while written < raw.count {
          let step = unsafe write(fd, base.advanced(by: written), raw.count - written)
          if step <= 0 { break }
          written += step
        }
      }
    }

    private static func runCompiler(executable: String, args: [String]) -> Int32 {
      let envStrings = [
        "PATH=/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
        "TMPDIR=/tmp",
      ]
      var cArgs = unsafe makeCStringArray(args)
      defer { unsafe freeCStringArray(cArgs) }
      var cEnv = unsafe makeCStringArray(envStrings)
      defer { unsafe freeCStringArray(cEnv) }
      var pid: pid_t = 0
      let spawnStatus = executable.withCString { cExec in
        unsafe posix_spawnp(&pid, cExec, nil, nil, &cArgs, &cEnv)
      }
      guard spawnStatus == 0 else { return spawnStatus }
      var waitStatus: Int32 = 0
      _ = unsafe waitpid(pid, &waitStatus, 0)
      return (waitStatus & 0x7F) == 0 ? ((waitStatus >> 8) & 0xFF) : -1
    }

    @unsafe
    private static func makeCStringArray(_ values: [String]) -> [UnsafeMutablePointer<CChar>?] {
      var result: [UnsafeMutablePointer<CChar>?] = unsafe []
      unsafe result.reserveCapacity(values.count + 1)
      for value in values {
        let dup: UnsafeMutablePointer<CChar>? = value.withCString { unsafe strdup($0) }
        unsafe result.append(dup)
      }
      unsafe result.append(nil)
      return unsafe result
    }

    @unsafe
    private static func freeCStringArray(_ pointers: [UnsafeMutablePointer<CChar>?]) {
      let count = unsafe pointers.count
      for idx in 0..<count {
        if let ptr = unsafe pointers[idx] {
          unsafe free(ptr)
        }
      }
    }
  }

  extension MockDylibHarness {
    private static func mockCSource(logPath: String, includeQueuedRaise: Bool) -> String {
      mockCHeaderAndTypes(logPath: logPath)
        + mockCBuilderFunctions()
        + mockCAdapterHelpers()
        + mockPlatformCSource(includeQueuedRaise: includeQueuedRaise)
    }

    private static func mockCHeaderAndTypes(logPath: String) -> String {
      """
      #include <stdatomic.h>
      #include <stddef.h>
      #include <stdint.h>
      #include <stdio.h>
      #include <stdlib.h>
      #include <string.h>

      typedef struct { double x0, y0, x1, y1; } mock_rect;
      typedef struct {
        uint8_t action;
        uint64_t target;
        uint8_t has_data;
        const char *string_value;
        double numeric_value;
      } mock_action_request;
      typedef void *(*tree_factory_fn)(void *);
      typedef void (*action_fn)(const mock_action_request *, void *);
      typedef void (*deact_fn)(void *);

      typedef struct {
        uint8_t role;
        mock_rect bounds;
        char label[64];
        char value[64];
        int disabled;
        uint32_t actions;
        int child_count;
      } mock_node;

      typedef struct {
        size_t cap;
        uint64_t focus;
        uint64_t root_id;
        int has_tree;
      } mock_update;

      typedef struct {
        action_fn on_action;
        void *action_ctx;
        int fired_actions;
      } mock_adapter;

      static const char *g_log_path = "\(logPath)";
      static atomic_int g_in_update = 0;
      static atomic_int g_freed = 0;

      static void append_log(const char *line) {
        FILE *f = fopen(g_log_path, "a");
        if (!f) return;
        fputs(line, f);
        fputc('\\n', f);
        fclose(f);
      }

      """
    }

    private static func mockCBuilderFunctions() -> String {
      """
      void *accesskit_node_new(uint8_t role) {
        mock_node *n = (mock_node *)calloc(1, sizeof(mock_node));
        if (n) n->role = role;
        return n;
      }
      void accesskit_node_set_label(void *p, const char *s) {
        mock_node *n = (mock_node *)p;
        if (n && s) snprintf(n->label, sizeof(n->label), "%s", s);
      }
      void accesskit_node_push_child(void *p, uint64_t c) {
        (void)c;
        mock_node *n = (mock_node *)p;
        if (n) n->child_count++;
      }
      void accesskit_node_set_bounds(void *p, mock_rect r) {
        mock_node *n = (mock_node *)p;
        if (n) n->bounds = r;
      }
      void accesskit_node_add_action(void *p, uint8_t a) {
        mock_node *n = (mock_node *)p;
        if (n && a < 32) n->actions |= (1u << a);
      }
      void accesskit_node_set_value(void *p, const char *s) {
        mock_node *n = (mock_node *)p;
        if (n && s) snprintf(n->value, sizeof(n->value), "%s", s);
      }
      void accesskit_node_set_disabled(void *p) {
        mock_node *n = (mock_node *)p;
        if (n) n->disabled = 1;
      }
      void *accesskit_tree_new(uint64_t root_id) {
        uint64_t *r = (uint64_t *)malloc(sizeof(uint64_t));
        if (r) *r = root_id;
        return r;
      }
      void *accesskit_tree_update_with_capacity_and_focus(size_t cap, uint64_t focus) {
        mock_update *u = (mock_update *)calloc(1, sizeof(mock_update));
        if (u) { u->cap = cap; u->focus = focus; }
        char buf[128];
        snprintf(buf, sizeof(buf), "UPDATE cap=%zu focus=%llu", cap, (unsigned long long)focus);
        append_log(buf);
        return u;
      }
      void accesskit_tree_update_push_node(void *up, uint64_t id, void *np) {
        (void)up;
        mock_node *n = (mock_node *)np;
        if (!n) return;
        char buf[256];
        snprintf(
          buf, sizeof(buf),
          "NODE id=%llu role=%u x0=%.1f y0=%.1f x1=%.1f y1=%.1f label=%s value=%s disabled=%d",
          (unsigned long long)id, (unsigned)n->role,
          n->bounds.x0, n->bounds.y0, n->bounds.x1, n->bounds.y1,
          n->label, n->value, n->disabled
        );
        append_log(buf);
        free(n);
      }
      void accesskit_tree_update_set_tree(void *up, void *tp) {
        mock_update *u = (mock_update *)up;
        uint64_t *r = (uint64_t *)tp;
        if (u && r) {
          u->root_id = *r;
          u->has_tree = 1;
          char buf[96];
          snprintf(buf, sizeof(buf), "TREE root=%llu", (unsigned long long)*r);
          append_log(buf);
        }
        free(r);
      }
      void accesskit_tree_update_free(void *up) { free(up); }

      """
    }

    private static func mockCAdapterHelpers() -> String {
      """
      static void run_update_common(mock_adapter *a, tree_factory_fn f, void *ctx) {
        if (atomic_fetch_add(&g_in_update, 1) != 0 || atomic_load(&g_freed) != 0) {
          append_log("CONCURRENT_RACE");
        }
        void *upd = f ? f(ctx) : NULL;
        if (upd) accesskit_tree_update_free(upd);
        if (a && a->on_action && !a->fired_actions) {
          a->fired_actions = 1;
          mock_action_request r1 = { 0, 2ULL, 0, NULL, 0.0 };
          a->on_action(&r1, a->action_ctx);
          mock_action_request r2 = { 20, 3ULL, 1, "hello-native", 42.5 };
          a->on_action(&r2, a->action_ctx);
        }
        atomic_fetch_sub(&g_in_update, 1);
      }

      static void free_common(mock_adapter *a) {
        if (atomic_load(&g_in_update) != 0) append_log("CONCURRENT_RACE");
        atomic_fetch_add(&g_freed, 1);
        append_log("ADAPTER_FREE");
        free(a);
      }

      __attribute__((destructor)) static void mock_destructor(void) {
        append_log("DYLIB_UNLOAD");
      }

      """
    }

    private static func mockPlatformCSource(includeQueuedRaise: Bool) -> String {
      let macRaise =
        includeQueuedRaise
        ? """
        void accesskit_macos_queued_events_raise(void *ev) {
          append_log("RAISE_EVENTS");
          free(ev);
        }
        """
        : ""
      return """
        #ifdef __APPLE__
        void *accesskit_macos_subclassing_adapter_for_window(
          void *win, tree_factory_fn init_fn, void *init_ctx, action_fn act_fn, void *act_ctx
        ) {
          if (!win) return NULL;
          mock_adapter *a = (mock_adapter *)calloc(1, sizeof(mock_adapter));
          if (!a) return NULL;
          a->on_action = act_fn;
          a->action_ctx = act_ctx;
          if (init_fn) {
            void *u = init_fn(init_ctx);
            if (u) accesskit_tree_update_free(u);
          }
          append_log("ADAPTER_NEW");
          return a;
        }
        void *accesskit_macos_subclassing_adapter_update_if_active(
          void *ad, tree_factory_fn f, void *ctx
        ) {
          run_update_common((mock_adapter *)ad, f, ctx);
          return malloc(16);
        }
        void accesskit_macos_subclassing_adapter_free(void *ad) {
          free_common((mock_adapter *)ad);
        }
        \(macRaise)
        #endif
        #ifdef __linux__
        void *accesskit_unix_adapter_new(
          tree_factory_fn init_fn, void *init_ctx,
          action_fn act_fn, void *act_ctx,
          deact_fn de_fn, void *de_ctx
        ) {
          (void)de_fn; (void)de_ctx;
          mock_adapter *a = (mock_adapter *)calloc(1, sizeof(mock_adapter));
          if (!a) return NULL;
          a->on_action = act_fn;
          a->action_ctx = act_ctx;
          if (init_fn) {
            void *u = init_fn(init_ctx);
            if (u) accesskit_tree_update_free(u);
          }
          append_log("ADAPTER_NEW");
          return a;
        }
        void accesskit_unix_adapter_update_if_active(void *ad, tree_factory_fn f, void *ctx) {
          run_update_common((mock_adapter *)ad, f, ctx);
        }
        void accesskit_unix_adapter_free(void *ad) { free_common((mock_adapter *)ad); }
        #endif
        """
    }
  }
#endif
