#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -f "$HOME/.cargo/env" ]]; then
	. "$HOME/.cargo/env"
fi

echo "Mohawk Nexus bootstrap"
echo "Root: $ROOT_DIR"
echo

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
	echo "ERROR: $ROOT_DIR is not a git checkout." >&2
	echo "Clone the superproject with submodules, then re-run:" >&2
	echo "  git clone --recurse-submodules https://github.com/rwilliamspbg-ops/Mohawk-Nexus.git" >&2
	exit 1
fi

if [[ -f "$ROOT_DIR/.gitmodules" ]]; then
	mapfile -t submodule_paths < <(
		git config -f .gitmodules --get-regexp '^submodule\..*\.path$' | awk '{print $2}'
	)
	missing=()
	for path in "${submodule_paths[@]}"; do
		if [ ! -f "$ROOT_DIR/$path/go.mod" ] && [ ! -f "$ROOT_DIR/$path/Cargo.toml" ]; then
			if [ -d "$ROOT_DIR/$path" ] && [ -n "$(ls -A "$ROOT_DIR/$path" 2>/dev/null)" ]; then
				echo "ERROR: $path exists but is not a populated component." >&2
				echo "Run: git submodule update --init --recursive --force -- $path" >&2
				exit 1
			fi
			missing+=("$path")
		fi
	done

	if [ "${#missing[@]}" -gt 0 ]; then
		echo "Initializing missing submodules: ${missing[*]}"
		git submodule update --init --recursive -- "${missing[@]}"
	else
		echo "Submodules already present."
	fi
else
	echo "WARNING: no .gitmodules; component sources must already be present." >&2
fi

echo
echo "Checking workspace status..."
bash "$ROOT_DIR/scripts/workspace_status.sh"
echo
echo "Recommended next commands:"
echo "  make verify-full"
echo "  make lint"
