#!/usr/bin/env bash
# 仅使用 Runner 现有索引，版本变化时允许重新发布已校验的归档。
set -euo pipefail
shopt -s nullglob
# InRelease 内含 Packages 摘要，单个归档仍通过 apt-cache 官方索引核验。
indexes=(/var/lib/apt/lists/*ubuntu*_InRelease)
if (( ! ${#indexes[@]} )); then
  exit 0
fi
sha256sum "${indexes[@]}" | sha256sum | cut -d ' ' -f 1
