#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/build/engine/cc-same}"
command -v cargo >/dev/null || { echo "cargo was not found. Install Rust with rustup: https://rustup.rs" >&2; exit 1; }
cd "$ROOT/engine"
TARGETS=(aarch64-apple-darwin x86_64-apple-darwin)
rustup target add "${TARGETS[@]}" >/dev/null
for target in $TARGETS; do
  cargo build --release --locked --target "$target" --bin cc-same
done
mkdir -p "$(dirname "$OUT")"
lipo -create target/aarch64-apple-darwin/release/cc-same target/x86_64-apple-darwin/release/cc-same -output "$OUT"
echo "$OUT"
