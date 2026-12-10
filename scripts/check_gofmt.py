#!/usr/bin/env python3
"""Check Go formatting without tripping on CRLF worktrees.

gofmt always emits LF. On Windows checkouts that store CRLF, a plain
`gofmt -l` reports every file even when its syntax/indentation is already
canonical. This checker compares LF-normalized originals against gofmt output,
so only real formatting differences fail.
"""
from __future__ import annotations

import argparse
import os
import subprocess
import sys
import tempfile
from pathlib import Path


def normalize_eol(data: bytes) -> bytes:
    return data.replace(b"\r\n", b"\n").replace(b"\r", b"\n")


def gofmt(data: bytes) -> bytes:
    with tempfile.NamedTemporaryFile(suffix=".go", delete=False) as handle:
        handle.write(data)
        path = handle.name
    try:
        result = subprocess.run(
            ["gofmt", path],
            check=False,
            capture_output=True,
        )
    finally:
        os.unlink(path)
    if result.returncode != 0:
        raise RuntimeError(result.stderr.decode("utf-8", "replace").strip())
    return result.stdout


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "dirs",
        nargs="*",
        default=["."],
        help="Directories to scan (default: current directory).",
    )
    args = parser.parse_args()

    if not _have_gofmt():
        print("ERROR: gofmt not found; install Go and add it to PATH.", file=sys.stderr)
        return 2

    checked = 0
    unformatted: list[Path] = []
    errors: list[tuple[Path, str]] = []

    for directory in args.dirs:
        root = Path(directory)
        if not root.exists():
            print(f"ERROR: directory not found: {root}", file=sys.stderr)
            return 2
        for path in sorted(root.rglob("*.go")):
            if not path.is_file():
                continue
            checked += 1
            raw = path.read_bytes()
            normalized = normalize_eol(raw)
            try:
                formatted = gofmt(normalized)
            except Exception as exc:  # noqa: BLE001 - report per-file
                errors.append((path, str(exc)))
                continue
            if formatted != normalized:
                unformatted.append(path)

    if errors:
        for path, error in errors:
            print(f"ERROR: could not format {path}: {error}", file=sys.stderr)
        return 2

    if unformatted:
        print("gofmt formatting differences detected:", file=sys.stderr)
        for path in unformatted:
            print(f"  {path}", file=sys.stderr)
        print(
            "Fix with `gofmt -w` in the owning repository, commit, and push "
            "before updating the submodule pin.",
            file=sys.stderr,
        )
        return 1

    print(f"gofmt OK ({checked} Go files)")
    return 0


def _have_gofmt() -> bool:
    try:
        subprocess.run(["gofmt", "version"], check=False, capture_output=True)
    except FileNotFoundError:
        return False
    return True


if __name__ == "__main__":
    raise SystemExit(main())
