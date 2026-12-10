#!/usr/bin/env python3
"""Fast, dependency-free documentation and DocC metadata verifier for Serena."""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys

LINK_RE = re.compile(r'!?\[[^\]]*\]\(([^)\s]+)(?:\s+"[^"]*")?\)')
DOC_LINK_RE = re.compile(r"<doc:([A-Za-z0-9_.\-]+)>")
INLINE_CODE_RE = re.compile(r"`[^`]*`")

STALE_PIN_FILES = [
    "docs/building-and-packaging.md",
    "README.md",
    "llms.txt",
    "llms-full.txt",
]

REQUIRED_VERCEL_REWRITES = {
    "/docs/documentation/:path*": "/docs/index.html",
    "/docs/tutorials/:path*": "/docs/index.html",
    "/docs/index": "/docs/index.html",
}

REQUIRED_LLMS_HEADERS = ["/llms.txt", "/llms-full.txt"]


def iter_unquoted_markdown_lines(text: str):
    """Yield (lineno, line) pairs skipping fenced code blocks."""
    in_fence = False
    fence_marker = ""
    for lineno, line in enumerate(text.splitlines(), 1):
        stripped = line.lstrip()
        if stripped.startswith("```") or stripped.startswith("~~~"):
            marker = stripped[:3]
            if not in_fence:
                in_fence = True
                fence_marker = marker
            elif stripped.startswith(fence_marker):
                in_fence = False
                fence_marker = ""
            continue
        if in_fence:
            continue
        yield lineno, line


def collect_markdown_files(root: pathlib.Path) -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    for rel in ["README.md", "PLAN.md", "CHANGELOG.md", "llms.txt", "llms-full.txt"]:
        path = root / rel
        if path.exists():
            files.append(path)
    for rel_dir in [
        ".agents/skills/serena",
        "docs",
        "research",
        "Sources/Serena/Serena.docc",
    ]:
        directory = root / rel_dir
        if directory.exists():
            files.extend(sorted(directory.rglob("*.md")))
    return files


def check_relative_links(root: pathlib.Path, errors: list[str]) -> int:
    files = collect_markdown_files(root)
    for path in files:
        text = path.read_text(encoding="utf-8")
        for lineno, line in iter_unquoted_markdown_lines(text):
            cleaned = INLINE_CODE_RE.sub("", line)
            for match in LINK_RE.finditer(cleaned):
                target = match.group(1)
                if target.startswith(("http://", "https://", "mailto:", "#", "doc:")):
                    continue
                path_part = target.split("#", 1)[0].split("?", 1)[0]
                if not path_part:
                    continue
                resolved = (path.parent / path_part).resolve()
                if not resolved.exists():
                    rel = path.relative_to(root)
                    errors.append(f"Broken relative link in {rel}:{lineno}: '{target}'")
    return len(files)


def check_stale_pins(root: pathlib.Path, errors: list[str]) -> None:
    targets: list[pathlib.Path] = []
    docc_dir = root / "Sources/Serena/Serena.docc"
    if docc_dir.exists():
        targets.extend(sorted(docc_dir.glob("*.md")))
    for rel in STALE_PIN_FILES:
        path = root / rel
        if path.exists():
            targets.append(path)

    for path in targets:
        text = path.read_text(encoding="utf-8")
        for lineno, line in enumerate(text.splitlines(), 1):
            if 'from: "0.2.0"' in line:
                rel = path.relative_to(root)
                errors.append(f"Stale SwiftPM pin 'from: \"0.2.0\"' in {rel}:{lineno}")


def check_docc_catalog(root: pathlib.Path, errors: list[str]) -> int:
    docc_dir = root / "Sources/Serena/Serena.docc"
    if not docc_dir.is_dir():
        errors.append("Missing DocC catalog directory: Sources/Serena/Serena.docc")
        return 0

    md_files = sorted(docc_dir.glob("*.md"))
    existing_articles = {p.stem for p in md_files}
    root_doc = docc_dir / "Serena.md"
    if not root_doc.exists():
        errors.append("Missing root DocC landing page: Sources/Serena/Serena.docc/Serena.md")
        return 0

    for path in md_files:
        text = path.read_text(encoding="utf-8")
        for lineno, line in iter_unquoted_markdown_lines(text):
            cleaned = INLINE_CODE_RE.sub("", line)
            for match in DOC_LINK_RE.finditer(cleaned):
                article = match.group(1)
                if article not in existing_articles:
                    rel = path.relative_to(root)
                    errors.append(
                        f"Unresolved DocC article link <doc:{article}> in {rel}:{lineno}"
                    )

    root_text = root_doc.read_text(encoding="utf-8")
    topics_idx = root_text.find("## Topics")
    if topics_idx == -1:
        errors.append("Sources/Serena/Serena.docc/Serena.md is missing a '## Topics' section")
        topics_section = ""
    else:
        topics_section = root_text[topics_idx:]

    curated_articles = set(DOC_LINK_RE.findall(topics_section))
    non_root_guides = sorted(a for a in existing_articles if a != "Serena")
    for guide in non_root_guides:
        if guide not in curated_articles:
            errors.append(
                f"DocC guide '{guide}.md' is not curated under '## Topics' in Serena.md"
            )

    if len(non_root_guides) < 15 or len(md_files) < 16:
        errors.append(
            f"Expected at least 16 DocC markdown files (Serena.md + 15 guides), "
            f"found {len(md_files)} ({len(non_root_guides)} non-root)"
        )

    return len(non_root_guides)


def check_vercel_json(root: pathlib.Path, errors: list[str]) -> None:
    vercel_path = root / "vercel.json"
    if not vercel_path.exists():
        errors.append("Missing vercel.json at repository root")
        return

    try:
        data = json.loads(vercel_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        errors.append(f"Invalid JSON in vercel.json: {exc}")
        return

    if not isinstance(data, dict):
        errors.append("vercel.json root must be a JSON object")
        return

    rewrites = {
        entry.get("source"): entry.get("destination")
        for entry in data.get("rewrites", [])
        if isinstance(entry, dict)
    }
    for src, dst in REQUIRED_VERCEL_REWRITES.items():
        if rewrites.get(src) != dst:
            errors.append(
                f"vercel.json missing rewrite '{src}' -> '{dst}'"
            )

    header_map: dict[str, dict[str, str]] = {}
    for block in data.get("headers", []):
        if not isinstance(block, dict):
            continue
        source = block.get("source")
        if not isinstance(source, str):
            continue
        kv: dict[str, str] = {}
        for item in block.get("headers", []):
            if isinstance(item, dict) and isinstance(item.get("key"), str):
                kv[item["key"].lower()] = str(item.get("value", ""))
        header_map[source] = kv

    for target in REQUIRED_LLMS_HEADERS:
        ct = header_map.get(target, {}).get("content-type", "")
        if "text/plain" not in ct or "utf-8" not in ct.lower():
            errors.append(
                f"vercel.json missing 'text/plain; charset=utf-8' Content-Type header for '{target}'"
            )


def check_basic_yaml_hygiene(path: pathlib.Path, rel_label: str, errors: list[str]) -> str | None:
    if not path.exists():
        errors.append(f"Missing required YAML file: {rel_label}")
        return None
    text = path.read_text(encoding="utf-8")
    for lineno, line in enumerate(text.splitlines(), 1):
        if "\t" in line:
            errors.append(f"Tab indentation in YAML file {rel_label}:{lineno}")
    return text


def check_spi_yml(root: pathlib.Path, errors: list[str]) -> None:
    text = check_basic_yaml_hygiene(root / ".spi.yml", ".spi.yml", errors)
    if text is None:
        return

    if not re.search(r"^version:\s*1\s*$", text, re.MULTILINE):
        errors.append(".spi.yml must declare 'version: 1'")
    if not re.search(r"^builder:\s*$", text, re.MULTILINE):
        errors.append(".spi.yml must declare 'builder:'")
    if not re.search(r"^\s+configs:\s*$", text, re.MULTILINE):
        errors.append(".spi.yml must declare 'builder.configs'")

    match = re.search(r"documentation_targets:\s*\[([^\]]+)\]", text)
    if not match:
        errors.append(".spi.yml must declare 'documentation_targets: [Serena, SerenaTooling]'")
        return
    targets = [item.strip().strip("'\"") for item in match.group(1).split(",") if item.strip()]
    for required in ("Serena", "SerenaTooling"):
        if required not in targets:
            errors.append(f".spi.yml documentation_targets missing '{required}'")


def check_workflow_run_blocks(rel: str, text: str, errors: list[str]) -> None:
    """Validate workflow run: blocks for non-empty bodies and zero unsafe interpolations."""
    lines = text.splitlines()
    in_run_block = False
    run_indent = 0
    run_start_line = 0
    run_has_content = False

    def finalize_run_block() -> None:
        if in_run_block and not run_has_content:
            errors.append(f"Empty run: block in {rel}:{run_start_line}")

    for lineno, line in enumerate(lines, 1):
        stripped = line.lstrip(" ")
        indent = len(line) - len(stripped)
        if in_run_block:
            if stripped and indent <= run_indent:
                finalize_run_block()
                in_run_block = False
            else:
                if stripped and not stripped.startswith("#"):
                    run_has_content = True
                if "${{ inputs." in line or "${{ needs." in line:
                    errors.append(
                        f"Unsafe GitHub Actions expression in run: block at {rel}:{lineno}"
                    )
                continue
        key_part = stripped[2:].lstrip(" ") if stripped.startswith("- ") else stripped
        if key_part.startswith("run:"):
            rhs = key_part[4:].strip()
            if rhs in ("|", "|-", "|+", ">", ">-", ">+"):
                in_run_block = True
                run_indent = indent
                run_start_line = lineno
                run_has_content = False
            elif not rhs or rhs in ('""', "''") or rhs.startswith("#"):
                errors.append(f"Empty run: block in {rel}:{lineno}")
            elif "${{ inputs." in rhs or "${{ needs." in rhs:
                errors.append(
                    f"Unsafe GitHub Actions expression in run: line at {rel}:{lineno}"
                )
    finalize_run_block()


def check_workflows(root: pathlib.Path, errors: list[str]) -> None:
    for rel in (".github/workflows/ci.yml", ".github/workflows/docs.yml"):
        text = check_basic_yaml_hygiene(root / rel, rel, errors)
        if text is None:
            continue
        for required_key in ("name:", "on:", "jobs:"):
            if not re.search(rf"^{re.escape(required_key)}", text, re.MULTILINE):
                errors.append(f"{rel} missing top-level '{required_key}'")
        check_workflow_run_blocks(rel, text, errors)
        if rel == ".github/workflows/docs.yml":
            for required_cmd in (
                "scripts/verify-docs.py",
                "scripts/build-docs.sh",
                "vercel deploy --prebuilt",
            ):
                if required_cmd not in text:
                    errors.append(f"{rel} missing expected command reference '{required_cmd}'")


def check_forbidden_doc_tokens(root: pathlib.Path, errors: list[str]) -> None:
    targets: list[pathlib.Path] = []
    docc_dir = root / "Sources/Serena/Serena.docc"
    if docc_dir.exists():
        targets.extend(sorted(docc_dir.glob("*.md")))
    readme = root / "README.md"
    if readme.exists():
        targets.append(readme)

    forbidden = [
        (re.compile(r"\bSize2D\b"), "nonexistent type 'Size2D' (use SIMD2<Float>)"),
        (re.compile(r"\bPoint2D\b"), "nonexistent type 'Point2D' (use SIMD2<Float>)"),
        (
            re.compile(r"\bReadDirectoryChangesW\b"),
            "inaccurate Windows API 'ReadDirectoryChangesW' (use FindFirstChangeNotificationW)",
        ),
    ]
    for path in targets:
        text = path.read_text(encoding="utf-8")
        rel = path.relative_to(root)
        for lineno, line in enumerate(text.splitlines(), 1):
            for pattern, reason in forbidden:
                if pattern.search(line):
                    errors.append(f"{rel}:{lineno}: {reason}")


def check_lucide_attribution(root: pathlib.Path, errors: list[str]) -> None:
    doc_path = root / "docs/building-and-packaging.md"
    license_path = root / "docs/licenses/LUCIDE-LICENSE.txt"
    if not license_path.exists():
        errors.append("Missing Lucide license notice: docs/licenses/LUCIDE-LICENSE.txt")
    if not doc_path.exists():
        errors.append("Missing docs/building-and-packaging.md")
        return

    text = doc_path.read_text(encoding="utf-8")
    for needle in ("Lucide", "1.89.0", "ISC", "docs/licenses/LUCIDE-LICENSE.txt"):
        if needle not in text:
            errors.append(
                f"docs/building-and-packaging.md missing required attribution token '{needle}'"
            )


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify Serena documentation & DocC metadata.")
    parser.add_argument(
        "--root",
        default=str(pathlib.Path(__file__).resolve().parent.parent),
        help="Repository root directory",
    )
    args = parser.parse_args()
    root = pathlib.Path(args.root).resolve()

    errors: list[str] = []
    scanned_files = check_relative_links(root, errors)
    check_stale_pins(root, errors)
    guide_count = check_docc_catalog(root, errors)
    check_vercel_json(root, errors)
    check_spi_yml(root, errors)
    check_workflows(root, errors)
    check_forbidden_doc_tokens(root, errors)
    check_lucide_attribution(root, errors)

    if errors:
        print(f"Documentation verification FAILED ({len(errors)} issue(s)):", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print(
        "Documentation verification passed: "
        f"{scanned_files} Markdown files checked, "
        f"{guide_count} curated DocC guides, "
        "0 broken links, 0 stale 0.2.0 pins, valid vercel.json/.spi.yml/ci.yml/docs.yml, "
        "0 forbidden API tokens, Lucide 1.89.0 ISC verified."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
