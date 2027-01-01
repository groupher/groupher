#!/usr/bin/env bash
# 只统计安装后的 store，不读取包内容或输出目录。
set -euo pipefail

store=$(pnpm store path 2>/dev/null)
bytes=$(du -sb "$store" 2>/dev/null | cut -f1)
files=$(find "$store" -xdev -type f -printf . 2>/dev/null | wc -c)
printf 'pnpm-store-observation bytes=%d files=%d\n' "$bytes" "$files"
