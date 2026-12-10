#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# Use a relative path after cd: absolute POSIX paths are mangled when passed
# to native Windows executables from Git Bash (e.g. /c/... -> C:\c\...).
python3 scripts/validate_bridge_contract.py

echo "Bridge contract smoke passed"
