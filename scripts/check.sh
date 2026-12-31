#!/usr/bin/env bash
# Run from a checkout. Nothing is installed or published.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p _build
tmp=$(mktemp -d _build/interfaces.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
cp pkg.generated.mbti "$tmp/lib"
cp cmd/main/pkg.generated.mbti "$tmp/cli"
moon fmt --check
moon check --deny-warn
moon check --target all --deny-warn
moon info --target all
cmp pkg.generated.mbti "$tmp/lib"
cmp cmd/main/pkg.generated.mbti "$tmp/cli"
moon test --target all --deny-warn
moon build --target all --deny-warn
moon testcli test CLI.md
moon testcli test --target native CLI.md
bash scripts/parity.sh debug "$@"
moon check --target all --release --deny-warn
moon test --target all --release --deny-warn
moon build --target all --release --deny-warn
bash scripts/parity.sh release "$@"
moon doc --frozen
moon package --frozen --list
bash scripts/package-check.sh
