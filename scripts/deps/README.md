# Publishing Serena's native dependencies

The [manual workflow](../../.github/workflows/publish-binary-deps.yml) is for maintainers refreshing SDL3, wgpu-native or AccessKit C. A single release in `vercel-labs/serena` contains all twelve ZIPs, `checksums.json` and `CHECKSUMS.md`. Every ZIP includes the project licenses, notices, headers, Swift module map and SE-0482 static library metadata.

| Family | macOS | Linux | Windows |
| --- | --- | --- | --- |
| SerenaSDL3 | arm64, x86_64 | aarch64, x86_64 | x86_64 |
| SerenaWGPU | arm64, x86_64 | aarch64, x86_64 | x86_64 |
| SerenaAccessKit | arm64, x86_64 | x86_64 | arm64, x86_64 |

Each family has `-macos`, `-linux`, `-windows` and `-all` variants. The last contains the union of the other three. The AccessKit C release has no Linux aarch64 archive. SDL3 and WGPU lack Windows arm64 slices here. HarfBuzz builds separately from source.

## Refresh the pins

1. Change the version and corresponding versioned SHA-256 keys in [versions.json](versions.json). Use the authenticated GitHub CLI to inspect upstream releases and review the new digests. Check upstream signatures when available. Use the exact WebGPU headers submodule revision of the wgpu-native tag.
2. Review license and architecture changes. The Rust bundles include the upstream Cargo.lock inventory, which covers optional and build dependencies too. The lockfiles pin checksums for crate sources from crates.io. The packaging scripts read their license files without building those crates. Review the Rust and objc2 license revisions and any missing crate notices when updating.
3. Run the local checks below, then dispatch **Publish binary dependencies** with a new `deps-YYYY.MM.N` tag and leave **Publish** unchecked. Inspect the `release-assets` artifact and the checksums in the run summary. No release or tag is created in this mode.

## Publish from main

After the pin changes land on main, run the same workflow there with **Publish** checked. This rebuilds the artifacts, verifies all twelve checksums, creates provenance attestations, reserves a fresh tag and publishes the assets with `--latest=false`. The publish job alone has write access. An existing tag fails the run. If an interrupted publish leaves a reserved tag or a draft, investigate the run and choose a fresh tag for the next attempt. Never replace assets under an existing pin.

Use the checksums from the **published** release when updating `Package.swift`. Copy the published `checksums.json` to `docs/native/$TAG.json`, update the release constant in [the verification script](../check-native-manifest.swift) and run `bash scripts/check-native-manifest.sh` on each host. Update the release links in the README, DocC and third-party notices. The workflow fixes ZIP ordering, permissions and timestamps. Native compilers, LLVM archive rewriting and compression libraries can still differ between builds. Before landing the manifest update, download the release, verify the checksums and attestations, and test a clean consumer on each supported host.

```bash
download=$(mktemp -d)
gh release download "$TAG" --repo vercel-labs/serena --dir "$download"
cd "$download"
for file in *.artifactbundle.zip; do
  test "$(swift package compute-checksum "$file")" = "$(jq -r --arg f "$file" '.[$f]' checksums.json)" || exit 1
  gh attestation verify "$file" --repo vercel-labs/serena || exit 1
done
```

The initial `deps-2026.12.3` release was assembled locally from verified binaries. It predates workflow attestations. Its package pins, included licenses, integrity checks and ABI audits apply as usual.

## Run locally

Use Python 3.11 or newer, an authenticated `gh` session and a fresh scratch directory. These commands run from the repository root.

```bash
python3 -B -m unittest discover -s scripts/deps
work=$(mktemp -d)
python3 -B scripts/deps/sources.py "$work/inputs"
python3 -B scripts/deps/sources.py --offline "$work/inputs"
```

The workflow builds SDL3 on the native runners using [build-sdl3.sh](build-sdl3.sh). Both Linux builds use Ubuntu 22.04 to preserve the glibc 2.35 baseline. For a local replay, download the five SDL install trees from the same workflow run into `$work/dist` and use LLVM 22 on PATH. The repackager verifies its inputs again offline. It requires a new output directory and fails on mismatched architectures, absent entry points, strong Rust exception symbols on Linux or an incomplete AccessKit rename on Windows.

```bash
gh run download "$RUN_ID" --repo vercel-labs/serena --dir "$work/dist" \
  --pattern 'macos-*' --pattern 'windows-*' --pattern 'linux-*'
python3 -B scripts/deps/package.py "$work/inputs" "$work/dist" "$work/release"
# Run the SwiftPM ABI audit inside a Swift 6.4.4 Linux environment with unzip.
bash scripts/deps/audit.sh "$work/release"
```

SwiftPM audits the variants compatible with the audit host. The separate LLVM checks cover all fifteen slices.
