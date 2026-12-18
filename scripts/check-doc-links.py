#!/usr/bin/env python3
"""Check that relative links in the tracked Markdown files point at something.

Offline: only links to files and headings inside this repository are checked.
http(s), mailto and bare-anchor-in-other-site links are left alone.

For each `[text](target)` and `![alt](target)`:
  - the file part must exist (relative to the linking file, or to the repo
    root when it starts with `/`)
  - a `#heading` part, when the target is a Markdown file, must match a
    heading in it (GitHub's anchor rules)

Fenced code blocks and inline code are skipped, so example links in a code
sample do not count.

Usage: ./scripts/check-doc-links.py [--root DIR] [FILE.md ...]
Exit codes: 0 every link resolves, 1 at least one does not
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote

LINK = re.compile(r"!?\[[^\]\n]*\]\(\s*<?([^)\s>]+)>?(?:\s+\"[^\"]*\")?\s*\)")
FENCE = re.compile(r"^\s*(```|~~~)")
INLINE_CODE = re.compile(r"`[^`\n]*`")
HEADING = re.compile(r"^\s{0,3}#{1,6}\s+(.*?)\s*#*\s*$")
EXTERNAL = re.compile(r"^[a-zA-Z][a-zA-Z0-9+.-]*:")


def tracked_markdown(root: Path) -> list[Path]:
    out = subprocess.run(["git", "ls-files", "*.md"], cwd=root, capture_output=True, text=True, check=True)
    return [root / line for line in out.stdout.splitlines() if line]


def prose_lines(path: Path):
    """Yield (line_number, text) outside fenced code blocks, inline code removed."""
    fence = None
    for number, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
        match = FENCE.match(line)
        if match:
            if fence is None:
                fence = match.group(1)
            elif match.group(1) == fence:
                fence = None
            continue
        if fence is None:
            yield number, INLINE_CODE.sub("", line)


def anchors(path: Path) -> set[str]:
    """The anchors GitHub generates for a file's headings."""
    seen: dict[str, int] = {}
    result = set()
    fence = None
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        fenced = FENCE.match(line)
        if fenced:
            if fence is None:
                fence = fenced.group(1)
            elif fenced.group(1) == fence:
                fence = None
            continue
        if fence is not None:
            continue
        match = HEADING.match(line)
        if not match:
            continue
        text = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", match.group(1))   # link text only
        slug = re.sub(r"[^\w\- ]", "", text.lower()).replace(" ", "-")
        count = seen.get(slug, 0)
        seen[slug] = count + 1
        result.add(slug if count == 0 else f"{slug}-{count}")
    return result


def check_file(path: Path, root: Path, anchor_cache: dict[Path, set[str]]) -> list[str]:
    problems = []
    for number, line in prose_lines(path):
        for match in LINK.finditer(line):
            target = match.group(1)
            if EXTERNAL.match(target) or target.startswith("//"):
                continue
            file_part, _, fragment = target.partition("#")
            file_part = unquote(file_part)
            if file_part.startswith("/"):
                dest = root / file_part.lstrip("/")
            elif file_part:
                dest = path.parent / file_part
            else:
                dest = path
            where = f"{path.relative_to(root)}:{number}"
            if not dest.exists():
                problems.append(f"{where}: {target} -> no such file")
                continue
            if fragment and dest.is_file() and dest.suffix.lower() == ".md":
                if dest not in anchor_cache:
                    anchor_cache[dest] = anchors(dest)
                if unquote(fragment).lower() not in anchor_cache[dest]:
                    problems.append(f"{where}: {target} -> no heading '#{fragment}' in {dest.relative_to(root)}")
    return problems


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("files", nargs="*", type=Path)
    args = parser.parse_args()
    root = args.root.resolve()
    files = [f.resolve() for f in args.files] or tracked_markdown(root)

    anchor_cache: dict[Path, set[str]] = {}
    problems = []
    for path in files:
        problems.extend(check_file(path, root, anchor_cache))

    for problem in problems:
        print(f"✗ {problem}")
    if problems:
        print(f"\n{len(problems)} broken link(s) in {len(files)} Markdown file(s)")
        return 1
    print(f"  every relative link in {len(files)} Markdown file(s) resolves")
    return 0


if __name__ == "__main__":
    sys.exit(main())
