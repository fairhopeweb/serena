"""Fetch pinned GitHub releases and license files, or verify an offline cache."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import re
import subprocess
import time
import urllib.request

from bundle import slices
from notices import crates

PINS = json.loads(Path(__file__).with_name("versions.json").read_text())
VERSIONS = PINS["versions"]


def wgpu_name(key):
    os, arch = key.split("-")
    if arch == "arm64":
        arch = "aarch64"
    if os == "windows":
        arch += "-msvc"
    return f"wgpu-{os}-{arch}-release.zip"


def github_files(sdl_only=False):
    # Use the complete, versioned path for each pin. Upstream WGPU archive
    # filenames are identical across releases.
    sdl = VERSIONS["SDL3"]
    yield f"SDL3-{sdl}.tar.gz", f"libsdl-org/SDL/releases/download/release-{sdl}/SDL3-{sdl}.tar.gz"
    if sdl_only:
        return
    ak = VERSIONS["AccessKit"]
    wgpu = "v" + VERSIONS["WGPU"]
    yield f"accesskit-c-{ak}.zip", f"AccessKit/accesskit-c/releases/download/{ak}/accesskit-c-{ak}.zip"
    yield "accesskit-Cargo.lock", f"AccessKit/accesskit-c/contents/Cargo.lock?ref={ak}"
    for key in slices("WGPU"):
        filename = wgpu_name(key)
        yield filename, f"gfx-rs/wgpu-native/releases/download/{wgpu}/{filename}"
    for name in ("Cargo.lock", "LICENSE.MIT", "LICENSE.APACHE"):
        yield f"wgpu-{name}", f"gfx-rs/wgpu-native/contents/{name}?ref={wgpu}"
    yield "webgpu-LICENSE", f"webgpu-native/webgpu-headers/contents/LICENSE?ref={VERSIONS['webgpu-headers']}"
    for name in ("COPYRIGHT", "LICENSE-MIT", "LICENSE-APACHE"):
        yield f"rust-{name}", f"rust-lang/rust/contents/{name}?ref={VERSIONS['rust']}"
    yield "objc2-0.5-LICENSE", f"madsmtm/objc2/contents/LICENSE.txt?ref={VERSIONS['objc2-0.5']}"
    yield "objc2-0.6-LICENSE", f"madsmtm/objc2/contents/LICENSE.md?ref={VERSIONS['objc2-0.6']}"


def verify(path, sha256):
    with path.open("rb") as file:
        digest = hashlib.file_digest(file, "sha256").hexdigest()
    if digest != sha256:
        raise ValueError(f"SHA-256 mismatch for {path} (expected {sha256}, got {digest})")


def download_github(path, source):
    if "/releases/download/" in source:
        repo, asset = source.split("/releases/download/")
        tag, name = asset.split("/")
        cmd = ["gh", "release", "download", tag, "--repo", repo, "--pattern", name, "--output", "-"]
    else:
        cmd = ["gh", "api", "-H", "Accept: application/vnd.github.raw+json", "repos/" + source]
    with path.open("xb") as file:
        subprocess.run(cmd, stdout=file, check=True)


def validate_or_fetch(inputs, *, download=False, sdl_only=False):
    inputs.mkdir(parents=True, exist_ok=True)
    files = list(github_files(sdl_only))
    for _, source in files:
        if not re.fullmatch("[0-9a-f]{64}", PINS["sha256"].get(source, "")):
            raise ValueError(f"Missing SHA-256 for {source}")
    for name, source in files:
        path = inputs / name
        if download and not path.exists():
            download_github(path, source)
        verify(path, PINS["sha256"][source])
    if sdl_only:
        return

    def fetch_crate(package):
        name = package["name"]
        target = inputs / f"{name}-{package['version']}.crate"
        if download and not target.exists():
            url = f"https://static.crates.io/crates/{name}/{target.name}"
            for attempt in range(3):
                try:
                    with urllib.request.urlopen(url, timeout=45) as response:
                        data = response.read()
                    break
                except OSError:
                    if attempt == 2:
                        raise
                    time.sleep(2 ** attempt)
            target.write_bytes(data)
        verify(target, package["checksum"])

    packages = {}
    for family in ("wgpu", "accesskit"):
        for crate in crates(inputs / f"{family}-Cargo.lock"):
            packages[crate["checksum"]] = crate
    with ThreadPoolExecutor(8) as pool:
        list(pool.map(fetch_crate, packages.values()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", type=Path)
    parser.add_argument("--sdl-only", action="store_true")
    parser.add_argument("--offline", action="store_true")
    args = parser.parse_args()
    validate_or_fetch(args.inputs, download=not args.offline, sdl_only=args.sdl_only)
