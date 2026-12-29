#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
APP_NAME='Groupher Dev Hub.app'
APP_IDENTIFIER='com.groupher.devhub'
BUILT_APP="$REPO_ROOT/local/dev-hub/src-tauri/target/release/bundle/macos/$APP_NAME"
INSTALLED_APP="/Applications/$APP_NAME"
LSREGISTER='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
CARGO_MIRROR_MODE="${GROUPHER_CARGO_MIRROR:-official}"
RSPROXY_CONFIG_URL='https://rsproxy.cn/index/config.json'

fail() {
  echo "Dev Hub app setup failed: $*" >&2
  exit 1
}

validate_cargo_mirror_mode() {
  case "$CARGO_MIRROR_MODE" in
    official|rsproxy|auto) ;;
    *)
      fail "unsupported GROUPHER_CARGO_MIRROR value: $CARGO_MIRROR_MODE (expected official, rsproxy, or auto)"
      ;;
  esac

  if [[ "$CARGO_MIRROR_MODE" == 'rsproxy' ]]; then
    rsproxy_is_reachable || fail 'RsProxy is unavailable.'
  fi
}

require_macos_build_tools() {
  [[ "$(uname -s)" == 'Darwin' ]] || fail 'this target currently supports macOS only.'
  command -v xcode-select >/dev/null 2>&1 || fail 'xcode-select is unavailable.'
  xcode-select -p >/dev/null 2>&1 ||
    fail 'install Xcode Command Line Tools first with: xcode-select --install'
  command -v bun >/dev/null 2>&1 ||
    fail 'install Bun 1.5.0 before running make dev.app.'
}

install_rust_if_needed() {
  if command -v cargo >/dev/null 2>&1 || [[ -x "$HOME/.cargo/bin/cargo" ]]; then
    return
  fi

  local rust_target
  case "$(uname -m)" in
    arm64) rust_target='aarch64-apple-darwin' ;;
    x86_64) rust_target='x86_64-apple-darwin' ;;
    *) fail "unsupported Mac architecture: $(uname -m)" ;;
  esac

  local rustup_dir
  rustup_dir="$(mktemp -d "${TMPDIR:-/tmp}/groupher-rustup.XXXXXX")"
  trap 'rm -rf "$rustup_dir"' EXIT

  echo 'Rust is missing; downloading the official rustup installer…'
  curl --proto '=https' --tlsv1.2 --fail --silent --show-error \
    --output "$rustup_dir/rustup-init" \
    "https://static.rust-lang.org/rustup/dist/$rust_target/rustup-init"
  curl --proto '=https' --tlsv1.2 --fail --silent --show-error \
    --output "$rustup_dir/rustup-init.sha256" \
    "https://static.rust-lang.org/rustup/dist/$rust_target/rustup-init.sha256"

  local expected_checksum
  local actual_checksum
  expected_checksum="$(awk '{print $1}' "$rustup_dir/rustup-init.sha256")"
  actual_checksum="$(shasum -a 256 "$rustup_dir/rustup-init" | awk '{print $1}')"
  [[ "$expected_checksum" == "$actual_checksum" ]] ||
    fail 'the downloaded rustup installer failed checksum verification.'

  chmod +x "$rustup_dir/rustup-init"
  "$rustup_dir/rustup-init" -y --profile minimal --default-toolchain stable
  rm -rf "$rustup_dir"
  trap - EXIT
}

run_pnpm() {
  if command -v corepack >/dev/null 2>&1; then
    corepack pnpm "$@"
  elif command -v pnpm >/dev/null 2>&1; then
    pnpm "$@"
  else
    fail 'pnpm is unavailable and this Node.js installation does not include Corepack.'
  fi
}

rsproxy_is_reachable() {
  curl --proto '=https' --tlsv1.2 --fail --silent --show-error \
    --connect-timeout 5 --max-time 10 \
    --output /dev/null "$RSPROXY_CONFIG_URL"
}

build_desktop_app() {
  local -a cargo_args=(--locked)
  local use_rsproxy='false'

  case "$CARGO_MIRROR_MODE" in
    official)
      echo 'Using the official crates.io registry.'
      ;;
    rsproxy)
      use_rsproxy='true'
      ;;
    auto)
      if rsproxy_is_reachable; then
        use_rsproxy='true'
      else
        echo 'RsProxy is unavailable; using the official crates.io registry.'
      fi
      ;;
  esac

  if [[ "$use_rsproxy" == 'true' ]]; then
    echo 'Using the RsProxy crates.io mirror.'
    cargo_args+=(
      --config 'source.crates-io.replace-with="rsproxy-sparse"'
      --config 'source.rsproxy-sparse.registry="sparse+https://rsproxy.cn/index/"'
    )
  fi

  if run_pnpm --filter @groupher/local-dev-hub run desktop:build -- "${cargo_args[@]}"; then
    return
  fi

  if [[ "$use_rsproxy" == 'true' && "$CARGO_MIRROR_MODE" == 'auto' ]]; then
    echo 'RsProxy build failed; retrying with the official crates.io registry…' >&2
    run_pnpm --filter @groupher/local-dev-hub run desktop:build -- --locked
    return
  fi

  fail 'the desktop application build failed.'
}

install_app_bundle() {
  [[ -d "$BUILT_APP" ]] || fail "the build did not produce $BUILT_APP"
  codesign --verify --deep --strict "$BUILT_APP" ||
    fail 'the generated application does not have a valid code signature.'

  if [[ -d "$INSTALLED_APP" ]]; then
    local installed_identifier
    installed_identifier="$(
      plutil -extract CFBundleIdentifier raw -o - "$INSTALLED_APP/Contents/Info.plist" 2>/dev/null ||
        true
    )"
    [[ "$installed_identifier" == "$APP_IDENTIFIER" ]] ||
      fail "refusing to replace an unexpected application at $INSTALLED_APP"
    osascript -e "tell application id \"$APP_IDENTIFIER\" to quit" >/dev/null 2>&1 || true

    local attempt
    for attempt in {1..50}; do
      if ! pgrep -f "$INSTALLED_APP/Contents/MacOS/groupher-dev-hub" >/dev/null 2>&1; then
        break
      fi
      sleep 0.1
    done
    pgrep -f "$INSTALLED_APP/Contents/MacOS/groupher-dev-hub" >/dev/null 2>&1 &&
      fail 'the running Dev Hub application did not quit; close it and retry.'
  fi

  ditto "$BUILT_APP" "$INSTALLED_APP"
  codesign --verify --deep --strict "$INSTALLED_APP" ||
    fail 'the installed application failed code-signature verification.'
  "$LSREGISTER" -f "$INSTALLED_APP"
  open "$INSTALLED_APP"
}

validate_cargo_mirror_mode
require_macos_build_tools
install_rust_if_needed
export PATH="$HOME/.cargo/bin:$PATH"

cd "$REPO_ROOT"
echo 'Installing JavaScript dependencies…'
run_pnpm install --frozen-lockfile

echo 'Building the production Dev Hub…'
run_pnpm --filter @groupher/local-dev-hub run build

echo 'Building the signed Dev Hub application…'
build_desktop_app

echo 'Installing and opening Groupher Dev Hub…'
install_app_bundle
echo 'Groupher Dev Hub is ready in /Applications.'
