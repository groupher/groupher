#!/usr/bin/env bash
# 仅使用 Runner 现有索引，版本变化时允许重新发布已校验的归档。
set -euo pipefail
shopt -s nullglob
indexes=(/var/lib/apt/lists/*ubuntu*_Packages*)
if (( ! ${#indexes[@]} )); then
  exit 0
fi
sha256sum "${indexes[@]}" | sha256sum | cut -d ' ' -f 1
