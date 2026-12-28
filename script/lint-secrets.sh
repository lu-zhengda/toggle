#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
exec gitleaks git --log-opts="--all" --redact --config .gitleaks.toml .
