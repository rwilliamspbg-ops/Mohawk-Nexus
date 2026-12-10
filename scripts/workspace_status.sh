#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ -f "$HOME/.cargo/env" ]]; then
	. "$HOME/.cargo/env"
fi

echo "Mohawk Nexus workspace status"
echo "Root: $ROOT_DIR"

if [ ! -f "$ROOT_DIR/go.work" ]; then
	echo "ERROR: go.work is missing." >&2
	echo "Run 'make bootstrap' (or restore go.work) before using workspace-level Go targets." >&2
	exit 1
fi

echo "Go workspace:"
cd "$ROOT_DIR"
go work edit -json

echo "Go modules:"
for dir in SMIP-MWP Sovereign-Mohawk-Proto sdk/go; do
	if [ -f "$ROOT_DIR/$dir/go.mod" ]; then
		echo "  ok       $dir"
	else
		echo "  MISSING  $dir (run 'make bootstrap')"
	fi
done

echo "Toolchains:"
if command -v cargo >/dev/null 2>&1; then
	echo "cargo: available"
else
	echo "cargo: unavailable"
fi

if command -v go >/dev/null 2>&1; then
	echo "go: available"
else
	echo "go: unavailable"
fi
