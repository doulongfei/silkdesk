#!/usr/bin/env bash
# Keep the existing local and Actions entry point.
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 scripts/sync-upstream.py "$@"
