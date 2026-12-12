# Troubleshooting and performance profiling

Measure CPU/GPU stage timings, enforce zero steady-frame allocations at 120 Hz, inspect live performance metrics, cache Metal pipelines, and diagnose GPU, display-server, and signing issues.

## Benchmarking with serena-bench and AllocationGate

Run the built-in release benchmark suite and strict zero-allocation steady-frame gate (`SerenaPerf.AllocationGate`):

```bash
# Build and run release CPU + zero-allocation steady-frame gate
swift build -c release --product serena-bench
.build/release/serena-bench --samples 3 --check-alloc

# Profile the selected rendering backend
swift run -c release serena-bench --gpu-profile --samples 30
```

`serena-bench` can fall back to the CPU reference renderer. Check the `Adapter:` line for
the backend and `hardware` flag before comparing timings.

`AllocationGate` measures allocation deltas during a steady-state workload. Compare results
using the same platform, adapter, build mode, and sample count. A passing benchmark applies to
that workload, not every application frame.

## Live profiling and memory telemetry

Connect to a running ``/SerenaAppTooling/ToolingApp`` as described in <doc:AgentInspectionAndMCP>.
Call the `serena_perf_metrics` MCP tool or the inspector's `perf.metrics` JSON-RPC method.

The response summarizes up to 120 recent frames, including median (`p50TotalMs`) and
95th-percentile (`p95TotalMs`) frame times. Pass `{"recentLimit": 30}` to inspect individual
stage timings and draw counts for up to 30 frames in `recentFrames`.

Check `backendKind` and `isUsingHardwareGPU` to confirm which renderer you're measuring.
`residentBytes` reports the process's current resident set size (RSS) in bytes, or `0` if
unavailable.

## Metal shader caching: MTLBinaryArchive and .metallib

On macOS, `swift run serena-metallib` precompiles the shader library. This is independent of
Metal's persistent pipeline cache. See <doc:MetalAndGPUBackends> for toolchain requirements,
output paths, and runtime selection.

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

**Fix**: The bundled Linux SDL3 archives include X11, not a native Wayland driver. Use
`SDL_VIDEO_DRIVER=x11` with X11 or XWayland. For native Wayland, install a compatible SDL3
built with Wayland support, set `SERENA_SDL3_LIB` to its absolute path, and launch with
`SDL_VIDEO_DRIVER=wayland` in a Wayland session. Setting the driver name alone can't add a
missing driver. Check the reported video driver before recording a native result.

For headless CI, `SDL_VIDEO_DRIVER=dummy` exercises the window loop without a compositor.
To capture without opening a window, set `SERENA_HEADLESS=1` or pass `--headless` to a
`ToolingApp`. In-process callers should use the async `run` methods on
``/SerenaAppTooling/SerenaAppRunner``. The synchronous `launch` methods require a live window.

### macOS: switching between SerenaMetal and wgpu-native

**Symptom**: You want to verify WebGPU parity on macOS or force deterministic CPU reference rendering.

**Fix**: Set `SERENA_GPU_BACKEND=metal`, `SERENA_GPU_BACKEND=wgpu` (when built with `--traits SerenaMetal,BundledWGPU,BundledSDL3,BundledAccessKit`), or `SERENA_GPU_BACKEND=ref`.

### macOS: Gatekeeper blocks a downloaded .app or .dmg

**Symptom**: Transferring an unsigned or ad-hoc-signed `.app` across Macs triggers a Gatekeeper warning.

**Diagnosis**: Run `codesign --verify --deep --strict MyApp.app` to check the bundle signature
and `spctl -a -vvv -t exec MyApp.app` to inspect Gatekeeper's assessment.

**Fix**: For external distribution, sign with a Developer ID certificate and notarize the app.
See <doc:PackagingAndDistribution> for the signing and notarization flags.

## See also

- <doc:MetalAndGPUBackends>
- <doc:TestingAndVerification>
- <doc:PackagingAndDistribution>
