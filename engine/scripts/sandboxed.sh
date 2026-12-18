#!/bin/zsh
# Bir komutu (cargo build, cargo test) ağsız, sahte ev klasörüyle ve kumlukta çalıştırır.
# Kullanım: scripts/sandboxed.sh <çalışma-klasörü> <komut> [argüman...]
set -euo pipefail
ENGINE_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
WORK_DIR="$1"; shift
mkdir -p "$WORK_DIR/home" "$WORK_DIR/tmp"
WORK_DIR="$(cd "$WORK_DIR" && pwd -P)"
REAL_HOME="$(cd "$HOME" && pwd -P)"
RUSTUP_HOME_DIR="${RUSTUP_HOME:-$REAL_HOME/.rustup}"
exec /usr/bin/sandbox-exec -f "$ENGINE_DIR/scripts/sandbox.sb" \
  -D REAL_HOME="$REAL_HOME" -D WORK_DIR="$WORK_DIR" -D ENGINE_DIR="$ENGINE_DIR" -D RUSTUP_HOME="$RUSTUP_HOME_DIR" \
  /usr/bin/env -i PATH="$PATH" HOME="$WORK_DIR/home" TMPDIR="$WORK_DIR/tmp/" \
  RUSTUP_HOME="$RUSTUP_HOME_DIR" CARGO_HOME="$WORK_DIR/cargo-home" CARGO_TARGET_DIR="$WORK_DIR/target" \
  CARGO_NET_OFFLINE=true "$@"
