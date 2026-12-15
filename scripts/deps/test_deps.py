"""Offline tests for release invariants. Real object files are checked by package.py."""

import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import bundle
import package
import sources


class TestDependencies(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def test_version_bumps_require_new_pins_before_download(self):
        for family in bundle.MODULES:
            with self.subTest(family=family), patch.dict(sources.VERSIONS, {family: "0.0.0"}):
                with self.assertRaisesRegex(ValueError, "Missing SHA-256"):
                    sources.validate_or_fetch(self.root)

    def test_all_sources_pinned(self):
        sources_by_name = dict(sources.github_files())
        self.assertEqual(set(sources_by_name.values()), set(sources.PINS["sha256"]))

    def test_corrupt_source(self):
        filename, _ = next(sources.github_files())
        (self.root / filename).write_bytes(b"corrupt")
        with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
            sources.validate_or_fetch(self.root, sdl_only=True)

    def test_wrong_architecture(self):
        with patch("subprocess.check_output", return_value="Arch: x86_64\nFormat: elf64-x86-64\n"):
            with self.assertRaisesRegex(ValueError, "architecture"):
                package.validate_library("SDL3", "linux-aarch64", self.root / "libSDL3.a")

    def test_linux_requires_weak_symbol(self):
        with patch("subprocess.check_output", return_value="Arch: aarch64\nFormat: elf64-littleaarch64\n"):
            for kind in ["T", "W", None]:
                text = " T wgpuCreateInstance\n"
                if kind:
                    text += f" {kind} rust_eh_personality\n"
                with patch("package.symbols", return_value=text):
                    if kind == "W":
                        package.validate_library("WGPU", "linux-aarch64", self.root)
                    else:
                        with self.assertRaisesRegex(ValueError, "weak"):
                            package.validate_library("WGPU", "linux-aarch64", self.root)

    def test_windows_requires_rename(self):
        with patch("subprocess.check_output", return_value="Arch: x86_64\nFormat: COFF-x86-64\n"):
            text = " T accesskit_node_new\n T serena_accesskit_eh_personality\n"
            with patch("package.symbols", return_value=text):
                package.validate_library("AccessKit", "windows-x86_64", self.root)
            with patch("package.symbols", return_value=text + " T rust_eh_personality\n"):
                with self.assertRaisesRegex(ValueError, "renamed"):
                    package.validate_library("AccessKit", "windows-x86_64", self.root)

    def test_all_bundles(self):
        lib = self.root / "lib"
        lib.write_bytes(b"library")
        with self.assertRaisesRegex(ValueError, "archive set"):
            bundle.write_checksums(self.root)
        for family, module in bundle.MODULES.items():
            libs = {key: lib for key in bundle.slices(family)}
            for platform in bundle.PLATFORMS:
                args = (self.root, family, "1", platform, package.module_headers(family),
                        {"LICENSE": b"license", "NOTICE.txt": b"notice"}, libs)
                path = bundle.write_bundle(*args)
                with self.assertRaises(FileExistsError):
                    bundle.write_bundle(*args)
                with ZipFile(path) as archive:
                    root = path.stem + "/"
                    info = json.loads(archive.read(root + "info.json"))
                    self.assertEqual(archive.read(root + "LICENSE"), b"license")
                    self.assertEqual(archive.read(root + "NOTICE.txt"), b"notice")
                    self.assertIn(module.encode(), archive.read(root + "include/module.modulemap"))
                    variants = info["artifacts"][module]["variants"]
                    expected = {"linux": 1 if family == "AccessKit" else 2,
                                "windows": 2 if family == "AccessKit" else 1, "macos": 2, "all": 5}
                    self.assertEqual(len(variants), expected[platform])
                    for variant in variants:
                        key = variant["path"].split("/")[0]
                        if platform != "all":
                            self.assertEqual(key.split("-")[0], platform)
                        self.assertEqual(variant["supportedTriples"], [bundle.TRIPLES[key]])
                        self.assertEqual(archive.read(root + variant["path"]), b"library")
        bundle.write_checksums(self.root)
        self.assertEqual(len(json.loads((self.root / "checksums.json").read_bytes())), 12)
