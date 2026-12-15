"""Assemble the desktop SwiftPM static libraries in deterministic ZIPs."""

import hashlib
import json
import zipfile

TRIPLES = {
    "macos-arm64": "arm64-apple-macosx",
    "macos-x86_64": "x86_64-apple-macosx",
    "linux-x86_64": "x86_64-unknown-linux-gnu",
    "linux-aarch64": "aarch64-unknown-linux-gnu",
    "windows-x86_64": "x86_64-unknown-windows-msvc",
    "windows-arm64": "aarch64-unknown-windows-msvc",
}
PLATFORMS = ("macos", "linux", "windows", "all")
MODULES = {"SDL3": "CSDL3Bin", "WGPU": "CWGPUNativeBin", "AccessKit": "CAccessKitBin"}
LIBRARIES = {
    "SDL3": ("libSDL3.a", "SDL3-static.lib"),
    "WGPU": ("libwgpu_native.a", "wgpu_native.lib"),
    "AccessKit": ("libaccesskit.a", "accesskit.lib"),
}


def slices(family):
    # These are the architectures present in the pinned upstream releases.
    missing = "linux-aarch64" if family == "AccessKit" else "windows-arm64"
    return [key for key in TRIPLES if key != missing]


def library(family, key):
    return LIBRARIES[family][int(key.startswith("windows-"))]


def json_bytes(obj):
    return (json.dumps(obj, indent=2) + "\n").encode()


def write_bundle(output, family, version, platform, headers, notices, libraries):
    root = f"Serena{family}-{platform}.artifactbundle"
    files = {**notices, **headers}
    variants = []
    for key in slices(family):
        if platform != "all" and not key.startswith(platform + "-"):
            continue
        path = f"{key}/lib/{library(family, key)}"
        files[path] = libraries[key].read_bytes()
        variants.append({
            "path": path,
            "supportedTriples": [TRIPLES[key]],
            "staticLibraryMetadata": {
                "headerPaths": ["include"],
                "moduleMapPath": "include/module.modulemap",
            },
        })
    files["info.json"] = json_bytes({
        "schemaVersion": "1.2",
        "artifacts": {
            MODULES[family]: {"version": version, "type": "staticLibrary", "variants": variants}
        },
    })
    path = output / (root + ".zip")
    with zipfile.ZipFile(path, "x") as archive:
        for name, data in sorted(files.items()):
            entry = zipfile.ZipInfo(f"{root}/{name}")
            entry.create_system = 3
            entry.external_attr = 0o100644 << 16
            archive.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    return path


def write_checksums(output):
    digests = {}
    for path in sorted(output.glob("*.artifactbundle.zip")):
        with path.open("rb") as file:
            digests[path.name] = hashlib.file_digest(file, "sha256").hexdigest()
    expected = {f"Serena{f}-{p}.artifactbundle.zip" for f in MODULES for p in PLATFORMS}
    if set(digests) != expected:
        raise ValueError(f"Unexpected archive set. Difference {set(digests) ^ expected}")
    (output / "checksums.json").write_bytes(json_bytes(digests))
    rows = ["| Archive | SHA-256 |", "| --- | --- |"]
    rows.extend(f"| {name} | {sha} |" for name, sha in digests.items())
    (output / "CHECKSUMS.md").write_text("\n".join(rows) + "\n")
