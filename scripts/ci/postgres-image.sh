#!/usr/bin/env bash
set -euo pipefail
tag=${1:?missing image tag}
if [[ "${GITHUB_ACTIONS:-}" = true && -n "${PG_CACHE_KEY:-}" ]]; then
  exec python3 scripts/ci/postgres-cache.py build "$tag"
fi
exec docker build -t "$tag" -f ops/postgres/Dockerfile ops/postgres
