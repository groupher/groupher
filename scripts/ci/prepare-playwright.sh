#!/usr/bin/env bash
# 缓存只供官方 APT 安装复用；索引缺失或不能核对 SHA256 的旧包一律丢弃。
set -euo pipefail
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config=''
cleanup() {
  if [ -n "$config" ]; then sudo rm -f "$config"; fi
}
trap 'status=$?; cleanup; exit "$status"' EXIT

configure_cache() {
  # 只允许本步骤专属的固定目录，拒绝目录和内容中的链接。
  [ "$PLAYWRIGHT_APT_CACHE" = "${RUNNER_TEMP:?}/groupher-playwright-apt" ] || return 1
  [[ "$PLAYWRIGHT_APT_CACHE" =~ ^/[a-zA-Z0-9_./-]+$ ]] || return 1
  [ ! -L "$PLAYWRIGHT_APT_CACHE" ] || return 1
  [ "$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$PLAYWRIGHT_APT_CACHE")" = "$PLAYWRIGHT_APT_CACHE" ] || return 1
  mkdir -p "$PLAYWRIGHT_APT_CACHE" || return
  [ -z "$(find "$PLAYWRIGHT_APT_CACHE" -type l -print -quit)" ] || return 1
  python3 "$script_dir/verify-apt-archives.py" "$PLAYWRIGHT_APT_CACHE" || return
  mkdir -p "$PLAYWRIGHT_APT_CACHE/partial" || return
  chmod 755 "$PLAYWRIGHT_APT_CACHE" "$PLAYWRIGHT_APT_CACHE/partial" || return
  config="/etc/apt/apt.conf.d/99-groupher-playwright-cache-$$"
  printf 'Dir::Cache::archives "%s/";\nAPT::Keep-Downloaded-Packages "true";\nBinary::apt-get::APT::Keep-Downloaded-Packages "true";\n' "$PLAYWRIGHT_APT_CACHE" | sudo tee "$config" >/dev/null || return
}

if [ "${GITHUB_ACTIONS:-false}" = true ] && [ -n "${PLAYWRIGHT_APT_CACHE:-}" ]; then
  if ! configure_cache; then
    cleanup
    config=''
    printf 'Full-stack APT cache unavailable; using the official cold install.\n'
  fi
fi

# 失败不重试，也不放宽签名校验、字体或浏览器安装要求。
pnpm exec playwright install --with-deps chromium

if [ -n "$config" ]; then
  # 只有准备发布的分片才按安装后的索引检查新归档，命中路径避免二次扫描。
  if [ "${PLAYWRIGHT_APT_PUBLISH:-false}" = true ]; then
    if ! python3 "$script_dir/verify-apt-archives.py" "$PLAYWRIGHT_APT_CACHE"; then
      printf 'Full-stack APT cache publication disabled after verification failure.\n'
      exit 0
    fi
  fi
  bytes=$(find "$PLAYWRIGHT_APT_CACHE" -maxdepth 1 -name '*.deb' -type f -exec wc -c {} + | awk 'END { print $1 + 0 }')
  count=$(find "$PLAYWRIGHT_APT_CACHE" -maxdepth 1 -name '*.deb' -type f | wc -l | tr -d ' ')
  printf 'Full-stack APT cache: packages=%s bytes=%s\n' "$count" "$bytes"
  if [ "$count" -gt 0 ] && [ -n "${GITHUB_OUTPUT:-}" ] && [ "${PLAYWRIGHT_APT_PUBLISH:-false}" = true ]; then
    printf 'apt-cache-ready=true\n' >> "$GITHUB_OUTPUT"
  fi
fi
