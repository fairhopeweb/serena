"""Collect upstream license files and notices for the shipped static libraries."""

import re
import tarfile
import tomllib
import zipfile


def crates(lock):
    for package in tomllib.loads(lock.read_text())["package"]:
        if "source" not in package:
            continue
        if package["source"] != "registry+https://github.com/rust-lang/crates.io-index":
            raise ValueError(f"Unknown registry for {package['name']}")
        yield package


def crate_text(path):
    with tarfile.open(path) as archive:
        meta = archive.extractfile(f"{path.stem}/Cargo.toml")
        package = tomllib.loads(meta.read().decode())["package"]
        name = package["name"]
        version = package["version"]
        license = package.get("license", package.get("license-file", ""))
        parts = [
            f"=== {name} {version} ({license}) ===",
            f"https://crates.io/crates/{name}/{version}",
            ", ".join(package.get("authors", [])),
        ]
        for member in sorted(archive, key=lambda f: f.name):
            filename = member.name.split("/")[-1]
            if (member.isfile() and re.match(r"(?i)(license|copying|notice|copyright|unlicense)", filename)
                    and not filename.endswith((".rs", ".html", ".json", ".c", ".cpp", ".h", ".java"))):
                parts.extend([member.name, archive.extractfile(member).read().decode().strip()])
        if len(parts) == 3:
            if package.get("repository") == "https://github.com/madsmtm/objc2":
                parts.append("See the objc2 notices above.")
            elif "Apache-2.0" in license:
                parts.append("See the Apache License, Version 2.0 above.")
            elif license == "CC0-1.0":
                parts.append("https://creativecommons.org/publicdomain/zero/1.0/legalcode")
            else:
                raise ValueError(f"Review missing license for {path}")
        return "\n".join(parts)


def rust_notices(inputs, family):
    parts = [
        "Rust and third-party notices\n\n"
        "This inventory covers the upstream Cargo.lock, including optional, build and "
        "platform-specific crates. Each library includes only a subset of these packages.",
    ]
    for name in ("rust-COPYRIGHT", "rust-LICENSE-APACHE", "rust-LICENSE-MIT",
                 "objc2-0.5-LICENSE", "objc2-0.6-LICENSE"):
        parts.append(name + "\n" + (inputs / name).read_text().strip())
    for crate in crates(inputs / f"{family.lower()}-Cargo.lock"):
        parts.append(crate_text(inputs / f"{crate['name']}-{crate['version']}.crate"))
    return ("\n\n".join(parts) + "\n").encode()


def collect(inputs, family, version):
    if family == "SDL3":
        root = f"SDL3-{version}"
        with tarfile.open(inputs / f"{root}.tar.gz") as archive:
            return {
                "LICENSE.txt": archive.extractfile(f"{root}/LICENSE.txt").read(),
                "CREDITS.md": archive.extractfile(f"{root}/CREDITS.md").read(),
                "LICENSE-yuv2rgb.txt": archive.extractfile(f"{root}/src/video/yuv2rgb/LICENSE").read(),
                "NOTICE.txt": (
                    f"SDL {version} from https://github.com/libsdl-org/SDL/releases/tag/release-{version}\n"
                    "Serena packages static builds with a SwiftPM module map and umbrella header.\n"
                ).encode(),
            }
    if family == "AccessKit":
        root = f"accesskit-c-{version}"
        with zipfile.ZipFile(inputs / f"{root}.zip") as archive:
            notices = {name: archive.read(f"{root}/{name}")
                       for name in ("LICENSE-MIT", "LICENSE-APACHE", "LICENSE.chromium", "AUTHORS")}
        origin = f"https://github.com/AccessKit/accesskit-c/releases/tag/{version}"
        edits = "Linux builds weaken rust_eh_personality. Windows builds rename it to serena_accesskit_eh_personality."
    elif family == "WGPU":
        notices = {
            "LICENSE.MIT": (inputs / "wgpu-LICENSE.MIT").read_bytes(),
            "LICENSE.APACHE": (inputs / "wgpu-LICENSE.APACHE").read_bytes(),
            "LICENSE-webgpu-headers": (inputs / "webgpu-LICENSE").read_bytes(),
        }
        origin = f"https://github.com/gfx-rs/wgpu-native/releases/tag/v{version}"
        edits = "Linux builds weaken rust_eh_personality."
    else:
        raise ValueError(f"Unknown family {family}")
    notices["NOTICE.txt"] = (
        f"{origin}\nSerena packages static builds with a SwiftPM module map and umbrella header.\n{edits}\n"
        "See THIRD_PARTY_NOTICES.txt for the upstream Rust dependency inventory and licenses.\n"
    ).encode()
    notices["THIRD_PARTY_NOTICES.txt"] = rust_notices(inputs, family)
    return notices
