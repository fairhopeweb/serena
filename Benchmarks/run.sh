#!/usr/bin/env zsh
set -euo pipefail

# Reproducible alternating cross-framework benchmark runner for Doc 13:
#   Serena (Swift 6.4 + SerenaMetal) vs. Rune (Rust + metal-backend) vs. SwiftUI (macOS)
#
# Usage:
#   ./Benchmarks/run.sh [--rune-path ../rune] [--rounds 5]

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"
RUNE_PATH="${REPO_ROOT:h}/rune"
ROUNDS=5

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rune-path)
      RUNE_PATH="$2"
      shift 2
      ;;
    --rounds)
      ROUNDS="$2"
      shift 2
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

RUNE_ABS="${RUNE_PATH:A}"
if [[ ! -d "$RUNE_ABS/crates/rune" ]]; then
  echo "Error: Rune checkout not found at $RUNE_ABS" >&2
  exit 1
fi

BUILD_SERENA="/tmp/serena-bench-build-serena"
BUILD_RUNE="/tmp/serena-bench-build-rune"
BUILD_SWIFTUI="/tmp/serena-bench-build-swiftui"
RESULTS_DIR="$SCRIPT_DIR/results"
mkdir -p "$RESULTS_DIR"

echo "=== Building Release Harnesses ==="
swift build -c release --package-path "$SCRIPT_DIR/SerenaBench" --scratch-path "$BUILD_SERENA"
CARGO_TARGET_DIR="$BUILD_RUNE" cargo build --release --features metal-backend --manifest-path "$SCRIPT_DIR/RuneBench/Cargo.toml"
swift build -c release --package-path "$SCRIPT_DIR/SwiftUIBench" --scratch-path "$BUILD_SWIFTUI"

find_bin() {
  local base="$1" name="$2"
  for cand in \
    "$base/out/Products/Release/$name" \
    "$base/release/$name" \
    "$base/arm64-apple-macosx/release/$name"; do
    if [[ -x "$cand" ]]; then
      echo "$cand"
      return 0
    fi
  done
  echo "Error: could not locate binary $name under $base" >&2
  return 1
}

BIN_SERENA="$(find_bin "$BUILD_SERENA" serena-fw-bench)"
BIN_RUNE="$(find_bin "$BUILD_RUNE" rune-fw-bench)"
BIN_SWIFTUI="$(find_bin "$BUILD_SWIFTUI" swiftui-fw-bench)"

echo "Serena bin : $BIN_SERENA"
echo "Rune bin   : $BIN_RUNE"
echo "SwiftUI bin: $BIN_SWIFTUI"

# Stripped binary sizes (measured on temporary copies so originals stay intact)
STRIP_TMP="/tmp/serena-bench-strip"
rm -rf "$STRIP_TMP" && mkdir -p "$STRIP_TMP"
cp "$BIN_SERENA" "$STRIP_TMP/serena-fw-bench" && strip -x "$STRIP_TMP/serena-fw-bench"
cp "$BIN_RUNE" "$STRIP_TMP/rune-fw-bench" && strip -x "$STRIP_TMP/rune-fw-bench"
cp "$BIN_SWIFTUI" "$STRIP_TMP/swiftui-fw-bench" && strip -x "$STRIP_TMP/swiftui-fw-bench"

SIZE_SERENA_BYTES=$(stat -f%z "$STRIP_TMP/serena-fw-bench")
SIZE_RUNE_BYTES=$(stat -f%z "$STRIP_TMP/rune-fw-bench")
SIZE_SWIFTUI_BYTES=$(stat -f%z "$STRIP_TMP/swiftui-fw-bench")
rm -rf "$STRIP_TMP"

# Run alternating benchmark rounds + B7 compile-time benchmarks via Python for exact stats & JSON
python3 - \
  "$REPO_ROOT" "$RUNE_ABS" "$RESULTS_DIR" "$ROUNDS" \
  "$BIN_SERENA" "$BIN_RUNE" "$BIN_SWIFTUI" \
  "$BUILD_SERENA" "$BUILD_RUNE" \
  "$SIZE_SERENA_BYTES" "$SIZE_RUNE_BYTES" "$SIZE_SWIFTUI_BYTES" <<'PYEOF'
import json
import os
import statistics
import subprocess
import sys
import tempfile
import time

(
    repo_root, rune_abs, results_dir, rounds_str,
    bin_serena, bin_rune, bin_swiftui,
    build_serena, build_rune,
    sz_serena, sz_rune, sz_swiftui,
) = sys.argv[1:]
rounds = int(rounds_str)

def cmd_out(args, cwd=None):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()

meta = {
    "cpu": cmd_out(["sysctl", "-n", "machdep.cpu.brand_string"]),
    "cores": int(cmd_out(["sysctl", "-n", "hw.ncpu"])),
    "ram_gib": round(int(cmd_out(["sysctl", "-n", "hw.memsize"])) / (1024 ** 3), 1),
    "os": cmd_out(["sw_vers", "-productVersion"]),
    "os_build": cmd_out(["sw_vers", "-buildVersion"]),
    "swift": cmd_out(["swift", "--version"]).splitlines()[0],
    "rustc": cmd_out(["rustc", "--version"]),
    "serena_sha": cmd_out(["git", "rev-parse", "--short", "HEAD"], cwd=repo_root),
    "rune_sha": cmd_out(["git", "rev-parse", "--short", "HEAD"], cwd=rune_abs),
    "loadavg_start": os.getloadavg(),
    "rounds": rounds,
    "stripped_binary_mib": {
        "serena": round(int(sz_serena) / (1024 * 1024), 2),
        "rune": round(int(sz_rune) / (1024 * 1024), 2),
        "swiftui": round(int(sz_swiftui) / (1024 * 1024), 2),
    },
}

bins = {"serena": bin_serena, "rune": bin_rune, "swiftui": bin_swiftui}
benches = ["b1_1k", "b1_5k", "b2", "b3_100k", "b3_1m", "b4", "b5", "b6"]
raw = {b: {"serena": [], "rune": [], "swiftui": []} for b in benches}

order_rotations = [
    ["serena", "rune", "swiftui"],
    ["rune", "swiftui", "serena"],
    ["swiftui", "serena", "rune"],
]

for b in benches:
    print(f"=== Running {b} ({rounds} alternating rounds) ===", flush=True)
    swiftui_timed_out = False
    for r in range(rounds):
        order = order_rotations[r % len(order_rotations)]
        for fw in order:
            if b == "b3_1m" and fw == "swiftui" and swiftui_timed_out:
                continue
            out = subprocess.check_output([bins[fw], "--bench", b], text=True).strip()
            line = [ln for ln in out.splitlines() if ln.strip().startswith("{")][-1]
            rec = json.loads(line)
            raw[b][fw].append(rec)
            if b == "b3_1m" and fw == "swiftui" and "timeout" in rec.get("notes", ""):
                swiftui_timed_out = True
            print(
                f"  round {r+1}/{rounds} {fw:7s} {b:7s}: "
                f"p50={rec['p50_ms']:.3f}ms p95={rec['p95_ms']:.3f}ms "
                f"fps={rec['fps']:.1f} drop={rec['dropped_frames']} rss={rec['rss_mib']:.1f}MiB",
                flush=True,
            )

# B7: Modifier-chain compile-time benchmark (50 & 100 chained modifiers, 5 cold invocations each)
print("=== Running B7 (50 & 100 modifier-chain compile time) ===", flush=True)
b7 = {"50": {}, "100": {}}
sdk_path = cmd_out(["xcrun", "--show-sdk-path"])

import glob

serena_mod_dir = None
for cand in [
    os.path.join(build_serena, "out", "Products", "Release"),
    os.path.join(build_serena, "release"),
    os.path.join(build_serena, "arm64-apple-macosx", "release"),
]:
    if os.path.isdir(cand) and any(f.endswith(".swiftmodule") for f in os.listdir(cand)):
        serena_mod_dir = cand
        break

serena_mm_args = []
for pat in [
    os.path.join(repo_root, "Sources", "*", "include", "module.modulemap"),
    os.path.join(build_serena, "checkouts", "swift-system", "Sources", "*", "include", "module.modulemap"),
    os.path.join(build_serena, "checkouts", "swift-system", "Sources", "*", "module.modulemap"),
]:
    for mm in sorted(glob.glob(pat)):
        serena_mm_args.extend(["-Xcc", f"-fmodule-map-file={mm}"])

rune_dep_dirs = []
rune_rlib = None
for cand in sorted(glob.glob(os.path.join(build_rune, "release", "build", "*", "*", "out"))):
    if os.path.isdir(cand):
        rune_dep_dirs.append(cand)
legacy_deps = os.path.join(build_rune, "release", "deps")
if os.path.isdir(legacy_deps):
    rune_dep_dirs.append(legacy_deps)
rune_rlib_cands = glob.glob(os.path.join(build_rune, "release", "build", "rune", "*", "out", "librune-*.rlib"))
if not rune_rlib_cands:
    rune_rlib_cands = glob.glob(os.path.join(legacy_deps, "librune-*.rlib"))
if rune_rlib_cands:
    rune_rlib_cands.sort(key=lambda p: os.path.getmtime(p), reverse=True)
    rune_rlib = rune_rlib_cands[0]

def make_serena_chain(n):
    mods = []
    for i in range(n):
        m = i % 5
        if m == 0:
            mods.append(f".padding({(i % 4) + 1})")
        elif m == 1:
            mods.append(".background(Color.blue)")
        elif m == 2:
            mods.append(f".cornerRadius({(i % 6) + 2})")
        elif m == 3:
            mods.append(".opacity(0.95)")
        else:
            mods.append(f".offset(x: {i % 3}, y: 0)")
    body = "Text(\"Chain\")\n      " + "\n      ".join(mods)
    return f"import Serena\nstruct ChainView: View {{\n  var body: some View {{\n    {body}\n  }}\n}}\n"

def make_swiftui_chain(n):
    mods = []
    for i in range(n):
        m = i % 5
        if m == 0:
            mods.append(f".padding({(i % 4) + 1})")
        elif m == 1:
            mods.append(".background(Color.blue)")
        elif m == 2:
            mods.append(f".cornerRadius({(i % 6) + 2})")
        elif m == 3:
            mods.append(".opacity(0.95)")
        else:
            mods.append(f".offset(x: {i % 3}, y: 0)")
    body = "Text(\"Chain\")\n      " + "\n      ".join(mods)
    return f"import SwiftUI\nstruct ChainView: View {{\n  var body: some View {{\n    {body}\n  }}\n}}\n"

def make_rune_chain(n):
    mods = []
    for i in range(n):
        m = i % 5
        if m == 0:
            mods.append(f".padding({(i % 4) + 1}.0)")
        elif m == 1:
            mods.append(".fill(Color::WHITE)")
        elif m == 2:
            mods.append(f".radius({(i % 6) + 2}.0)")
        elif m == 3:
            mods.append(".opacity(0.95)")
        else:
            mods.append(f".gap({i % 3}.0)")
    body = "el()" + "".join(mods)
    return f"use rune::{{Color, El, el}};\npub fn chain_view() -> El {{ {body} }}\n"

with tempfile.TemporaryDirectory(prefix="serena-b7-") as td:
    for n_str in ["50", "100"]:
        n = int(n_str)
        s_file = os.path.join(td, f"serena_{n}.swift")
        u_file = os.path.join(td, f"swiftui_{n}.swift")
        r_file = os.path.join(td, f"rune_{n}.rs")
        open(s_file, "w").write(make_serena_chain(n))
        open(u_file, "w").write(make_swiftui_chain(n))
        open(r_file, "w").write(make_rune_chain(n))

        cmds = {}
        if serena_mod_dir:
            cmds["serena"] = [
                "swiftc", "-typecheck", "-swift-version", "6",
                "-sdk", sdk_path, "-I", serena_mod_dir, *serena_mm_args, s_file,
            ]
        cmds["swiftui"] = [
            "swiftc", "-typecheck", "-swift-version", "6",
            "-sdk", sdk_path, u_file,
        ]
        if rune_rlib:
            dep_flags = []
            for d in rune_dep_dirs:
                dep_flags.extend(["-L", f"dependency={d}"])
            cmds["rune"] = [
                "rustc", "--edition=2024", "--crate-type=lib",
                "--emit=metadata", "-o", os.path.join(td, f"rune_{n}.rmeta"),
                *dep_flags,
                "--extern", f"rune={rune_rlib}",
                r_file,
            ]
        for fw, cmd in cmds.items():
            # 1 warmup + 5 measured cold invocations (record type-checker errors cleanly)
            warm = subprocess.run(cmd, capture_output=True, text=True)
            if warm.returncode != 0:
                err_line = next(
                    (ln.strip() for ln in warm.stderr.splitlines() if "error:" in ln),
                    warm.stderr.strip().splitlines()[-1] if warm.stderr.strip() else "compile error",
                )
                b7[n_str][fw] = {"failed": True, "error": err_line}
                print(f"  B7({n:3d}) {fw:7s}: FAILED ({err_line})", flush=True)
                continue
            samples = []
            for _ in range(5):
                t0 = time.perf_counter()
                subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                samples.append((time.perf_counter() - t0) * 1000.0)
            b7[n_str][fw] = {
                "failed": False,
                "p50_ms": round(statistics.median(samples), 2),
                "min_ms": round(min(samples), 2),
                "max_ms": round(max(samples), 2),
                "samples_ms": [round(x, 2) for x in samples],
            }
            print(f"  B7({n:3d}) {fw:7s}: median={b7[n_str][fw]['p50_ms']:.1f}ms (min={b7[n_str][fw]['min_ms']:.1f}, max={b7[n_str][fw]['max_ms']:.1f})", flush=True)

summary = {}
for b in benches:
    summary[b] = {}
    for fw in ["serena", "rune", "swiftui"]:
        recs = raw[b][fw]
        if not recs:
            continue
        p50s = [x["p50_ms"] for x in recs]
        p95s = [x["p95_ms"] for x in recs]
        p99s = [x["p99_ms"] for x in recs]
        maxs = [x["max_ms"] for x in recs]
        fpss = [x["fps"] for x in recs]
        drops = [x["dropped_frames"] for x in recs]
        rsss = [x["rss_mib"] for x in recs]
        summary[b][fw] = {
            "p50_ms": round(statistics.median(p50s), 3),
            "p95_ms": round(statistics.median(p95s), 3),
            "p99_ms": round(statistics.median(p99s), 3),
            "max_ms": round(statistics.median(maxs), 3),
            "p50_range_ms": [round(min(p50s), 3), round(max(p50s), 3)],
            "fps": round(statistics.median(fpss), 1),
            "dropped_frames": round(statistics.median(drops), 1),
            "realized_nodes": recs[-1]["realized_nodes"],
            "rss_mib": round(statistics.median(rsss), 2),
            "notes": recs[-1]["notes"],
            "rounds": len(recs),
        }

meta["loadavg_end"] = os.getloadavg()
payload = {"meta": meta, "summary": summary, "b7_compile": b7, "raw": raw}
out_json = os.path.join(results_dir, "latest.json")
with open(out_json, "w") as f:
    json.dump(payload, f, indent=2)

# Generate readable Markdown summary
md_lines = [
    "# Cross-Framework Benchmark Snapshot",
    "",
    f"- Hardware: {meta['cpu']} ({meta['cores']} cores, {meta['ram_gib']} GiB RAM)",
    f"- OS: macOS {meta['os']} ({meta['os_build']})",
    f"- Toolchains: `{meta['swift']}` · `{meta['rustc']}`",
    f"- Commits: Serena `{meta['serena_sha']}` · Rune `{meta['rune_sha']}` · Alternating rounds: `{rounds}`",
    "",
    "| Workload | Serena (Swift 6.4) | Rune (Rust) | SwiftUI (macOS) |",
    "| --- | --- | --- | --- |",
]

def fmt_lat(entry):
    if "timeout" in entry.get("notes", ""):
        return f"TIMEOUT (>20s, {entry['rss_mib']:.0f} MiB)"
    return f"`{entry['p50_ms']:.3f} ms` p50 (`{entry['p95_ms']:.3f}` p95, `{entry['rss_mib']:.1f} MiB`)"

for b, label in [
    ("b1_1k", "B1 — 1,000 stateful cards (1 leaf mutating)"),
    ("b1_5k", "B1 — 5,000 stateful cards (1 leaf mutating)"),
    ("b2", "B2 — 3,000-row streaming chat commit"),
    ("b3_100k", "B3 — 100,000 variable-height list jumps"),
    ("b3_1m", "B3 — 1,000,000 variable-height list jumps"),
    ("b4", "B4 — 1,000 springs real Metal (2560x1600)"),
]:
    md_lines.append(
        f"| {label} | {fmt_lat(summary[b]['serena'])} | {fmt_lat(summary[b]['rune'])} | {fmt_lat(summary[b]['swiftui'])} |"
    )

b5 = summary["b5"]
md_lines.append(
    f"| B5 — 120 Hz Metal under 25 ms app stalls | "
    f"`{b5['serena']['fps']:.1f} FPS`, `{int(b5['serena']['dropped_frames'])}` dropped (`{b5['serena']['p95_ms']:.2f} ms` p95) | "
    f"`{b5['rune']['fps']:.1f} FPS`, `{int(b5['rune']['dropped_frames'])}` dropped (`{b5['rune']['p95_ms']:.2f} ms` p95) | "
    f"`{b5['swiftui']['fps']:.1f} FPS`, `{int(b5['swiftui']['dropped_frames'])}` dropped (`{b5['swiftui']['p95_ms']:.2f} ms` p95) |"
)

b6 = summary["b6"]
md_lines.append(
    f"| B6 — Cold first Metal frame & RSS | "
    f"`{b6['serena']['p50_ms']:.1f} ms` (`{b6['serena']['rss_mib']:.1f} MiB`) | "
    f"`{b6['rune']['p50_ms']:.1f} ms` (`{b6['rune']['rss_mib']:.1f} MiB`) | "
    f"`{b6['swiftui']['p50_ms']:.1f} ms` (`{b6['swiftui']['rss_mib']:.1f} MiB`) |"
)

sb = meta["stripped_binary_mib"]
md_lines.append(
    f"| B6 — Stripped Release binary size | `{sb['serena']:.2f} MiB` | `{sb['rune']:.2f} MiB` | `{sb['swiftui']:.2f} MiB` (uses OS frameworks) |"
)

def fmt_b7(entry):
    if not entry:
        return "—"
    if entry.get("failed"):
        return "FAILED (type-checker timeout)"
    return f"`{entry['p50_ms']:.1f} ms`"

for n_str in ["50", "100"]:
    row = b7[n_str]
    md_lines.append(
        f"| B7 — {n_str}-modifier chain typecheck | "
        f"{fmt_b7(row.get('serena'))} | {fmt_b7(row.get('rune'))} | {fmt_b7(row.get('swiftui'))} |"
    )

out_md = os.path.join(results_dir, "summary.md")
with open(out_md, "w") as f:
    f.write("\n".join(md_lines) + "\n")

print(f"\nWrote {out_json} and {out_md}")
PYEOF
