"""Repackage SDL3 builds and pinned upstream static libraries without network access."""

import argparse
import re
import shutil
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory
import zipfile

import bundle
import notices
from sources import validate_or_fetch, VERSIONS, wgpu_name

INCLUDES = {
    "SDL3": '#include "SDL3/SDL.h"\n#if defined(__APPLE__)\n#include "SDL3/SDL_metal.h"\n#endif',
    "AccessKit": '#include "accesskit.h"',
    "WGPU": '#include "webgpu/webgpu.h"\n#include "webgpu/wgpu.h"',
}
ENTRY_POINTS = {"AccessKit": "accesskit_node_new", "WGPU": "wgpuCreateInstance", "SDL3": "SDL_GetVersion"}
PERSONALITY = "rust_eh_personality"
RENAMED = "serena_accesskit_eh_personality"


def module_headers(family):
    module = bundle.MODULES[family]
    guard = f"SERENA_{module.upper()}_H_"
    header = f"{module.lower()}.h"
    return {
        f"include/{header}": f"#ifndef {guard}\n#define {guard}\n{INCLUDES[family]}\n#endif\n".encode(),
        "include/module.modulemap": f'module {module} {{\n    header "{header}"\n    export *\n}}\n'.encode(),
    }


def symbols(path):
    return subprocess.run(["llvm-nm", "--defined-only", "-A", path], check=True,
                          text=True, capture_output=True).stdout


def fix_accesskit_windows(path):
    # A Windows .lib contains COFF import objects that llvm-objcopy cannot
    # rewrite. Modify only the object containing the conflicting definition.
    members = re.findall(rf"^.*:([^:]+):\s+\S+ T {PERSONALITY}$", symbols(path), re.M)
    if len(members) != 1 or not re.fullmatch(r"[\w.-]+\.o", members[0]):
        raise ValueError(f"Expected a single {PERSONALITY} definition in {path}")
    member = members[0]
    with TemporaryDirectory() as tmp:
        subprocess.run(["llvm-ar", "x", path.resolve(), member], cwd=tmp, check=True)
        subprocess.run(["llvm-objcopy", f"--redefine-sym={PERSONALITY}={RENAMED}", member],
                       cwd=tmp, check=True)
        subprocess.run(["llvm-ar", "r", path.resolve(), member], cwd=tmp, check=True)


def validate_library(family, key, path):
    platform, arch = key.split("-")
    info = subprocess.check_output(["llvm-readobj", "--file-headers", path], text=True)
    expected_arch = "x86_64" if arch == "x86_64" else "aarch64"
    expected_format = {"windows": "COFF-", "macos": "Mach-O ", "linux": "elf64-"}[platform]
    formats = set(re.findall(r"^Format: (.+)$", info, re.M))
    if (set(re.findall(r"^Arch: (.+)$", info, re.M)) != {expected_arch}
            or not formats or any(not f.startswith(expected_format) for f in formats)):
        raise ValueError(f"Wrong library format or architecture for {key} in {path}")
    defined = symbols(path)
    prefix = "_" if platform == "macos" else ""
    if not re.search(rf" T {prefix}{ENTRY_POINTS[family]}$", defined, re.M):
        raise ValueError(f"Missing {family} entry point in {path}")
    if platform == "linux" and family != "SDL3":
        if re.findall(rf" (\w) {PERSONALITY}$", defined, re.M) != ["W"]:
            raise ValueError(f"Expected weak {PERSONALITY} in {path}")
    if platform == "windows" and family == "AccessKit":
        if re.search(rf" {PERSONALITY}$", defined, re.M) or not re.search(rf" T {RENAMED}$", defined, re.M):
            raise ValueError(f"Expected renamed {RENAMED} in {path}")


def collect_sdl(dist, headers):
    include = dist / "macos-arm64" / "include"
    for path in (include / "SDL3").glob("*.h"):
        headers[f"include/SDL3/{path.name}"] = path.read_bytes()
    for name in ("SDL.h", "SDL_metal.h"):
        if not headers.get(f"include/SDL3/{name}"):
            raise ValueError(f"Missing {name} from SDL3 install")
    return {key: dist / key / "lib" / bundle.library("SDL3", key) for key in bundle.slices("SDL3")}


def collect_rust(inputs, tmp, family, headers):
    libs = {}
    for key in bundle.slices(family):
        platform, arch = key.split("-")
        filename = bundle.library(family, key)
        path = tmp / key / filename
        path.parent.mkdir(parents=True, exist_ok=True)
        if family == "AccessKit":
            root = f"accesskit-c-{VERSIONS[family]}"
            abi = "msvc/" if platform == "windows" else ""
            with zipfile.ZipFile(inputs / (root + ".zip")) as source:
                headers["include/accesskit.h"] = source.read(f"{root}/include/accesskit.h")
                path.write_bytes(source.read(f"{root}/lib/{platform}/{arch}/{abi}static/{filename}"))
            if platform == "windows":
                fix_accesskit_windows(path)
        else:
            with zipfile.ZipFile(inputs / wgpu_name(key)) as source:
                if source.read("wgpu-native-meta/wgpu-native-git-tag").decode().strip() != "v" + VERSIONS[family]:
                    raise ValueError(f"Wrong WGPU tag in {source.filename}")
                for name in ("include/webgpu/webgpu.h", "include/webgpu/wgpu.h"):
                    data = source.read(name).replace(b"\r\n", b"\n")
                    if headers.setdefault(name, data) != data:
                        raise ValueError(f"Inconsistent {name} in {source.filename}")
                path.write_bytes(source.read("lib/" + filename))
        if platform == "linux":
            subprocess.run(["llvm-objcopy", f"--weaken-symbol={PERSONALITY}", path], check=True)
        libs[key] = path
    return libs


def package(inputs, dist, output):
    for tool in ("llvm-readobj", "llvm-nm", "llvm-ar", "llvm-objcopy"):
        if not shutil.which(tool):
            raise RuntimeError(f"Missing {tool}")
    validate_or_fetch(inputs)
    output.mkdir(parents=True, exist_ok=False)
    with TemporaryDirectory() as tmp:
        for family in bundle.MODULES:
            version = VERSIONS[family]
            headers = module_headers(family)
            if family == "SDL3":
                libs = collect_sdl(dist, headers)
            else:
                libs = collect_rust(inputs, Path(tmp), family, headers)
            for key, path in libs.items():
                validate_library(family, key, path)
            licenses = notices.collect(inputs, family, version)
            for platform in bundle.PLATFORMS:
                print(bundle.write_bundle(output, family, version, platform, headers, licenses, libs))
    bundle.write_checksums(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", type=Path)
    parser.add_argument("sdl_install", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    package(args.inputs, args.sdl_install, args.output)
