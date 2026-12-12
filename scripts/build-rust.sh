#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/.cargo/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RUST_MANIFEST="$ROOT_DIR/rust/Cargo.toml"

PROFILE="debug"
CARGO_FLAGS=""
if [[ "${1:-}" == "--release" ]]; then
  PROFILE="release"
  CARGO_FLAGS="--release"
fi

echo "==> Building harmony-merge-core ($PROFILE)..."
cargo build --manifest-path "$RUST_MANIFEST" --lib $CARGO_FLAGS

TARGET_DIR="$ROOT_DIR/rust/target/$PROFILE"
STATIC_LIB="$TARGET_DIR/libharmony_merge_core.a"
DYLIB="$TARGET_DIR/libharmony_merge_core.dylib"

GEN_DIR="$ROOT_DIR/macos/Generated"
UNIFFI_TMP="$GEN_DIR/uniffi-raw"
UNIFFI_HEADERS="$GEN_DIR/UniFFIHeaders"
UNIFFI_SWIFT="$GEN_DIR/UniFFISwift"
CABI_HEADERS="$GEN_DIR/CABIHeaders"
LIB_DIR="$GEN_DIR/Lib"

rm -rf "$UNIFFI_TMP" "$UNIFFI_HEADERS" "$UNIFFI_SWIFT" "$CABI_HEADERS" "$LIB_DIR"
mkdir -p "$UNIFFI_TMP" "$UNIFFI_HEADERS" "$UNIFFI_SWIFT" "$CABI_HEADERS" "$LIB_DIR"

echo "==> Generating UniFFI Swift bindings..."
(
  cd "$ROOT_DIR/rust"
  cargo run --bin uniffi-bindgen -- \
    generate \
    --library "$DYLIB" \
    --language swift \
    --out-dir "$UNIFFI_TMP"
)

mv "$UNIFFI_TMP/harmony_merge_coreFFI.h" "$UNIFFI_HEADERS/"
mv "$UNIFFI_TMP/harmony_merge_coreFFI.modulemap" "$UNIFFI_HEADERS/module.modulemap"
mv "$UNIFFI_TMP/harmony_merge_core.swift" "$UNIFFI_SWIFT/"
rm -rf "$UNIFFI_TMP"

echo "==> Staging C ABI headers and static library..."
cp "$ROOT_DIR/rust/harmony-merge-core/include/harmony_merge_cabi.h" "$CABI_HEADERS/"
cp "$ROOT_DIR/rust/harmony-merge-core/include/module.modulemap" "$CABI_HEADERS/"
cp "$STATIC_LIB" "$LIB_DIR/libharmony_merge_core.a"

echo "==> Done: $LIB_DIR/libharmony_merge_core.a"
