# Troubleshooting and performance profiling

Measure CPU/GPU stage timings, enforce zero steady-frame allocations at 120 Hz, inspect live HUD overlays, cache Metal pipelines, and diagnose GPU, display-server, and signing issues.

## Benchmarking with serena-bench and AllocationGate

Run the built-in release benchmark suite and strict zero-allocation steady-frame gate (`SerenaPerf.AllocationGate`):

```bash
# Build and run release CPU + zero-allocation steady-frame gate
swift build -c release --product serena-bench
.build/release/serena-bench --samples 3 --check-alloc

# Run hardware GPU profiling across SerenaMetal or wgpu-native
SERENA_REQUIRE_GPU=1 swift run -c release serena-bench --gpu-profile --samples 30
```

`AllocationGate` wraps `malloc_zone_statistics` on macOS and `mallinfo2` on Linux (`CSerenaAlloc`) to assert `blocksDelta <= 0 && bytesDelta <= 0` across 120 steady-state 120 Hz frames. Use it inside `Swift Testing` performance suites to catch accidental heap allocations introduced in lowering, layout, or render-thread loops.

## Live profiling, diagnostics, and HUD overlays

Serena ships built-in instrumentation for both local profiling and production telemetry:

- **`ProductionDiagnosticsRecorder` (`SerenaPerf`)**: Records rolling frame-time histograms (`p50`/`p95`/`p99`), hitch spikes, and memory pressure anomalies into structured JSON reports with bounded overhead.
- **`PerfHUDOverlay` (`SerenaPerf`)**: Declarative overlay view displaying real-time FPS, target refresh rate, CPU/GPU frame times, a 60-frame sparkline, cache hit rates, and per-subsystem memory usage fed from `PerfHUDSnapshot`.
- **`KnobsHUDOverlay` (`SerenaInspector`)**: Floating developer HUD exposing registered `InspectorKnobStore` sliders, toggles, and text inputs directly inside a running desktop window.
- **``ProcessMetrics`` and ``MemoryRegistry`` (`SerenaCore`)**: Query OS physical footprint (`physFootprintBytes()`, `peakFootprintBytes()`, `residentBytes()`) and track accounted bytes across retained UI trees, glyph atlases, image atlases, and GPU buffers.
- **`serena_perf_metrics` MCP tool / `perf.metrics` RPC**: Reads the 120-frame ``FrameProfileSummary`` (`p50TotalMs`, `p95TotalMs`, lower/layout/encode/upload/submit/readback stage timings, draw/layer/instance counts, backend name, timestamp-query support, and process RSS) from any running ``/SerenaTooling/ToolingApp``.

## Metal shader caching: MTLBinaryArchive and .metallib

On macOS and iOS, `SerenaMetal` avoids repeated shader compilation across launches:

- **Automatic persistent `MTLBinaryArchive`**: `MetalBinaryArchiveCache` caches compiled pipeline states on disk keyed by `(device.name, osVersion, mslHash)` and flushes updated archives asynchronously off the frame loop.
- **Precompiled `.metallib` archives**: Run `scripts/compile-metallib.sh` to compile `MetalShaders.unifiedMSLSource` offline into a `.metallib` archive for zero runtime MSL compilation in production bundles.

## Common platform troubleshooting

### Linux: missing Vulkan ICD or software rendering fallback

**Symptom**: On headless Linux or containers, Serena falls back to `SerenaRef`, or `SERENA_REQUIRE_GPU=1 swift test` fails with no GPU adapter.

**Diagnosis**:

```bash
ldconfig -p | grep libvulkan
ls /usr/share/vulkan/icd.d/
```

**Fix**: Install the Vulkan loader and Mesa Lavapipe software driver (`sudo apt-get install -y libvulkan1 mesa-vulkan-drivers` on Debian/Ubuntu, or `sudo dnf install -y vulkan-loader mesa-vulkan-drivers` on Fedora). In headless environments without Wayland or X11, also set `SDL_VIDEO_DRIVER=dummy`.

### Linux: Wayland vs. X11 windowing driver selection

**Symptom**: A desktop window opens under XWayland instead of native Wayland, or fails to open inside a remote shell.

**Fix**: Inspect or override SDL3's video driver with `SDL_VIDEO_DRIVER=wayland`, `SDL_VIDEO_DRIVER=x11`, or `SDL_VIDEO_DRIVER=dummy` (headless CI). Set `SERENA_HEADLESS=1` (or pass `--headless`) to prevent ``/SerenaTooling/SerenaAppRunner`` from opening a window even when a display server is present.

### macOS: switching between SerenaMetal and wgpu-native

**Symptom**: You want to verify WebGPU parity on macOS or force deterministic CPU reference rendering.

**Fix**: Set `SERENA_GPU_BACKEND=metal`, `SERENA_GPU_BACKEND=wgpu` (when built with `--traits SerenaMetal,BundledWGPU,BundledSDL3,BundledAccessKit`), or `SERENA_GPU_BACKEND=ref`.

### macOS: Gatekeeper blocks a downloaded .app or .dmg

**Symptom**: Transferring an unsigned or ad-hoc-signed `.app` across Macs triggers a Gatekeeper warning.

**Diagnosis**: Check extended attributes with `xattr -l MyApp.app` (`com.apple.quarantine` confirms Gatekeeper quarantine).

**Fix**: For local internal testing, clear quarantine with `xattr -dr com.apple.quarantine MyApp.app`. For external distribution, build with Developer ID signing and notarization (`swift package --disable-sandbox serena --format dmg --sign "Developer ID Application: ..." --notarize-profile <profile>`) and verify with `spctl -a -vvv -t exec MyApp.app`. ``/SerenaTooling/AppPackager`` staples the inner `.app` before creating the `.dmg` so offline Gatekeeper checks pass.

## See also

- <doc:MetalAndGPUBackends>
- <doc:TestingAndVerification>
- <doc:PackagingAndDistribution>
