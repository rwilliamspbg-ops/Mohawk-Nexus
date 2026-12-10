SHELL := /usr/bin/env bash

.PHONY: setup bootstrap bridge-smoke verify verify-full validate-bridge generate-bridge generate-bridge-bindings verify-go verify-rust status lint lint-submodules fmt-all test-all verify-generated e2e-bridge-portable e2e-bridge-accelerated hardening-check policy-apply-kyverno policy-apply-gatekeeper policy-validate policy-validate-strict bench-go-sdk bench-compare

setup: bootstrap

bootstrap:
	bash ./scripts/bootstrap.sh

bridge-smoke:
	bash ./scripts/bridge_smoke.sh

generate-bridge:
	python3 ./scripts/generate_bridge_contract.py
	python3 ./scripts/generate_bridge_bindings.py

generate-bridge-bindings:
	python3 ./scripts/generate_bridge_bindings.py

# Read-only: never rewrite the manifest. Use `make generate-bridge` to update
# committed artifacts, then `make verify-generated` to prove they are in sync.
validate-bridge:
	python3 ./scripts/validate_bridge_contract.py

verify-go:
	@set -e; \
	for dir in ./SMIP-MWP ./Sovereign-Mohawk-Proto ./sdk/go; do \
		if [ ! -f "$$dir/go.mod" ]; then \
			echo "ERROR: missing Go module $$dir/go.mod" >&2; \
			echo "Run 'make bootstrap' (or 'git submodule update --init --recursive') first." >&2; \
			exit 1; \
		fi; \
	done; \
	for dir in ./SMIP-MWP ./Sovereign-Mohawk-Proto ./sdk/go; do \
		if [ "$$dir" = "./Sovereign-Mohawk-Proto" ] && [ -d "$$dir/internal/federation" ]; then \
			( cd "$$dir" && \
				pkgs=$$(GOWORK=off go list ./... | grep -v '/internal/federation$$' || true); \
				if [ -n "$$pkgs" ]; then \
					GOWORK=off go test $$pkgs; \
				fi; \
				GOWORK=off go test ./internal/federation ); \
		else \
			( cd "$$dir" && GOWORK=off go test ./... ); \
		fi; \
	done

verify-rust:
	@if [ ! -f ./SMIP-MWP-Rust/Cargo.toml ]; then \
		echo "ERROR: missing SMIP-MWP-Rust/Cargo.toml" >&2; \
		echo "Run 'make bootstrap' (or 'git submodule update --init --recursive') first." >&2; \
		exit 1; \
	fi
	@cd ./SMIP-MWP-Rust && \
		if [ -f "$$HOME/.cargo/env" ]; then . "$$HOME/.cargo/env"; fi && \
		cargo test --workspace --all-targets

lint:
	python3 -m py_compile ./scripts/*.py ./fl/*.py ./swip/*.py ./tests/*.py
	@for dir in ./SMIP-MWP ./Sovereign-Mohawk-Proto ./sdk/go; do \
		if [ ! -f "$$dir/go.mod" ]; then \
			echo "ERROR: missing Go module $$dir/go.mod" >&2; \
			exit 1; \
		fi; \
		( cd "$$dir" && GOWORK=off go vet ./... ) || exit 1; \
	done
	@python3 ./scripts/check_gofmt.py ./sdk/go
	@cd ./sdk/rust && cargo fmt --all -- --check
	@cd ./sdk/rust && cargo check --all-targets --all-features
	@python3 -c 'import black' 2>/dev/null || { echo "ERROR: black not installed; run: python3 -m pip install -r requirements-dev.txt" >&2; exit 1; }
	@python3 -m black --check --line-length 100 ./scripts ./fl ./swip ./tests ./sdk/python

# Component formatting is intentionally separate: submodule pins must be updated
# only after the formatting fix is committed and pushed in that component repo.
lint-submodules:
	@python3 ./scripts/check_gofmt.py ./SMIP-MWP ./Sovereign-Mohawk-Proto

fmt-all:
	python3 -m pip install --quiet 'black==24.10.0'
	python3 -m black --line-length 100 ./scripts ./fl ./swip ./tests ./sdk/python
	cd ./sdk/rust && cargo fmt --all
	cd ./sdk/typescript && npm install && if npm run | grep -q ' format'; then npm run -s format; else echo 'No format script in sdk/typescript/package.json; skipping'; fi

test-all:
	bash ./scripts/test_all_sdks.sh

e2e-bridge-portable:
	bash ./scripts/e2e_bridge_k8s.sh portable

e2e-bridge-accelerated:
	bash ./scripts/check_afxdp_prereqs.sh --require
	bash ./scripts/e2e_bridge_k8s.sh accelerated

hardening-check:
	bash ./scripts/check_k8s_runtime_hardening.sh accelerated

policy-apply-kyverno:
	kubectl apply -f ./k8s/policy/kyverno/mohawk-runtime-hardening.yaml

policy-apply-gatekeeper:
	kubectl apply -f ./k8s/policy/gatekeeper/template-mohawk-runtime-hardening.yaml
	kubectl apply -f ./k8s/policy/gatekeeper/constraint-mohawk-runtime-hardening.yaml

policy-validate:
	bash ./scripts/validate_admission_policies.sh

policy-validate-strict:
	bash ./scripts/validate_admission_policies.sh --require-present

# Regenerate in place, then fail if any committed artifact changed.
# This detects drift without silently accepting it: a stale tree fails the build.
verify-generated:
	python3 ./scripts/generate_bridge_contract.py
	python3 ./scripts/generate_bridge_bindings.py
	git diff --exit-code -- bridge/ sdk/go/mohawksdk/bridge_contract.go sdk/rust/src/bridge_contract.rs sdk/python/mohawk_sdk/bridge_contract.py sdk/typescript/src/bridgeContract.js

bench-go-sdk:
	@mkdir -p benchmarks/pr-run
	@set -o pipefail; go test ./sdk/go/mohawksdk -bench . -run '^$' -benchmem -count 10 2>&1 | tee benchmarks/pr-run/go-sdk-bench-pr.txt

bench-compare:
	python3 scripts/compare_benchmarks.py --bench-file benchmarks/pr-run/go-sdk-bench-pr.txt --baseline benchmarks/baselines/go_sdk_baseline.json --threshold-percent 10.0

# Root-only verification: generated bridge artifacts, contract schema, all Go modules,
# and a bridge smoke test. Does not require Rust.
verify: verify-generated validate-bridge verify-go bridge-smoke

# Full verification: add the Rust workspace. CI uses this because it checks out
# all three component repositories.
verify-full: verify verify-rust

status:
	bash ./scripts/workspace_status.sh
