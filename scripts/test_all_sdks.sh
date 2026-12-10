#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

PY="${PYTHON:-python3}"
if ! command -v "$PY" >/dev/null 2>&1; then
	PY=python
fi

log() {
  echo "[sdk-test] $*"
}

need_cmd() {
  local cmd="$1"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Missing required command: $cmd" >&2
    return 1
  fi
}

need_cmd "$PY"

# Install test dependencies on first run in a fresh environment. CI already
# installs them; this keeps local `make test-all` one-shot.
if ! "$PY" -c 'import prometheus_client, yaml, requests, pyinstrument, jsonschema' >/dev/null 2>&1; then
  echo "[sdk-test] installing Python test dependencies..."
  if ! "$PY" -m pip install -r requirements.txt; then
    echo "ERROR: failed to install Python test dependencies." >&2
    echo "Install them manually with: $PY -m pip install -r requirements.txt" >&2
    exit 1
  fi
fi

log "running root python tests"
"$PY" -m unittest discover -s tests -p 'test_*.py' -v

log "running python sdk conformance"
PYTHONPATH=sdk/python "$PY" -m unittest discover -s sdk/python/tests -p 'test_*.py' -v

log "running go sdk conformance"
need_cmd go
(
  cd sdk/go
  GOWORK=off go test ./... -v
)

log "running rust sdk conformance"
need_cmd cargo
(
  cd sdk/rust
  cargo test --all-targets --all-features
)

log "running typescript sdk conformance"
need_cmd npm
(
  cd sdk/typescript
  npm test
)

log "running bridge contract generation and validation"
"$PY" scripts/generate_bridge_contract.py
"$PY" scripts/generate_bridge_bindings.py
"$PY" scripts/validate_bridge_contract.py

log "all sdk checks passed"
