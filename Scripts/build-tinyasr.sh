#!/bin/bash
# Rebuilds Packages/TinyASR/libtinyasr.xcframework, the prebuilt speech library of the TinyASR
# engine, from one pinned upstream commit. Building the app, CI and Scripts/release.sh never run
# this: they link the checked-in library, so none of them needs Rust.
#
# Usage:  Scripts/build-tinyasr.sh            rebuild and replace the library
#         Scripts/build-tinyasr.sh --verify   rebuild and compare with the checked-in library
#
# Needs macOS on Apple Silicon with Xcode. The pinned Rust toolchain goes to a temporary folder
# that is removed at the end; nothing is installed on this Mac.
#
# To move to a newer upstream commit: change the two pins below, run this without arguments, then
# copy the header the script names and update Packages/TinyASR/README.md.

set -euo pipefail
cd "$(dirname "$0")/.."

TINYASR_REPO="https://github.com/dkaraush/tinyasr"
TINYASR_COMMIT="c2e03f26442ab2e4b9e14c3919a85eede2f86d84"
RUST_VERSION="1.101.0"
TARGET="aarch64-apple-darwin"
export MACOSX_DEPLOYMENT_TARGET="15.0"

PACKAGE="$PWD/Packages/TinyASR"
FRAMEWORK="$PACKAGE/libtinyasr.xcframework"
MODE="${1:-build}"
case "$MODE" in
  build|--verify) ;;
  *) echo "usage: Scripts/build-tinyasr.sh [--verify]" >&2; exit 2 ;;
esac
[ "$(uname -sm)" = "Darwin arm64" ] || { echo "error: needs an Apple Silicon Mac" >&2; exit 2; }

# The real path: cargo names some files by it, and the build must not (see RUSTFLAGS).
WORK="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT

echo "==> Rust $RUST_VERSION (temporary)"
export RUSTUP_HOME="$WORK/rustup" CARGO_HOME="$WORK/cargo"
curl --proto '=https' --tlsv1.2 -sSf -o "$WORK/rustup-init" \
  "https://static.rust-lang.org/rustup/dist/$TARGET/rustup-init"
chmod +x "$WORK/rustup-init"
"$WORK/rustup-init" -y --quiet --no-modify-path --profile minimal \
  --default-toolchain "$RUST_VERSION" --component rust-src >/dev/null 2>&1
export PATH="$CARGO_HOME/bin:$PATH"

echo "==> tinyasr ${TINYASR_COMMIT:0:12}"
# Without the repository's models (over 1 GB): only the sources are fetched.
git init -q "$WORK/src"
git -C "$WORK/src" remote add origin "$TINYASR_REPO"
git -C "$WORK/src" sparse-checkout set --no-cone '/src/' '/include/' '/Cargo.toml' '/LICENSE'
git -C "$WORK/src" fetch -q --depth 1 --filter=blob:none origin "$TINYASR_COMMIT"
git -C "$WORK/src" checkout -q FETCH_HEAD
[ "$(git -C "$WORK/src" rev-parse HEAD)" = "$TINYASR_COMMIT" ]
cmp "$WORK/src/include/tinyasr.h" "$PACKAGE/Sources/CTinyASR/include/tinyasr.h" || {
  echo "error: Sources/CTinyASR/include/tinyasr.h is not the header of this commit" >&2; exit 1
}

echo "==> cargo"
# Paths of the building Mac must not end up in a public binary.
export RUSTFLAGS="--remap-path-prefix=$WORK=/tinyasr"
# tinyasr aborts on a panic, but Rust's ready-made standard library is built to unwind. Its unwind
# handler would be one more than the three the app's binary can hold (C++, Objective-C and
# FluidAudio's Rust have them), so the standard library is built here too, to abort. Rust calls
# that unstable; the pinned version makes it safe to rely on.
export RUSTC_BOOTSTRAP=1
(cd "$WORK/src" && cargo rustc --quiet --release --features c-api --lib --crate-type staticlib \
  -Z build-std=std,panic_abort --target "$TARGET")
ARCHIVE="$WORK/src/target/$TARGET/release/libtinyasr.a"

echo "==> one object that shows only tinyasr_*"
# FluidAudio also ships a Rust library. Linked as they are, the two would each bring their own Rust
# runtime under the same names, so everything but the C functions is made local here.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
sed -n 's/^.*[ *]\(tinyasr_[a-z_]*\)(.*$/_\1/p' "$WORK/src/include/tinyasr.h" | sort -u >"$WORK/declared"
# nm fails on the archive's Rust metadata member after listing the rest, so its status is ignored;
# the comparison is the check.
{ nm -gU "$ARCHIVE" 2>/dev/null || true; } | awk '$3 ~ /^_tinyasr_/ {print $3}' \
  | sort -u >"$WORK/exports"
cmp "$WORK/declared" "$WORK/exports" || {
  echo "error: the library and its header do not name the same functions" >&2; exit 1
}
UNDEFINED=()
while IFS= read -r symbol; do UNDEFINED+=(-u "$symbol"); done <"$WORK/exports"
mkdir -p "$WORK/out"
xcrun ld -r -arch arm64 -platform_version macos "$MACOSX_DEPLOYMENT_TARGET" "$SDK_VERSION" \
  -exported_symbols_list "$WORK/exports" "${UNDEFINED[@]}" "$ARCHIVE" -o "$WORK/tinyasr.o"
xcrun strip -S -x "$WORK/tinyasr.o"
ZERO_AR_DATE=1 xcrun libtool -static -D -o "$WORK/out/libtinyasr.a" "$WORK/tinyasr.o"
nm -gU "$WORK/out/libtinyasr.a" | awk 'NF==3 {print $3}' | sort -u >"$WORK/visible"
cmp "$WORK/visible" "$WORK/exports" || { echo "error: other symbols are visible" >&2; exit 1; }
if xcrun size -m "$WORK/out/libtinyasr.a" | grep -q __gcc_except_tab; then
  echo "error: the library brings an unwind handler" >&2; exit 1
fi
if strings -a "$WORK/out/libtinyasr.a" | grep -q -e "$HOME" -e "$WORK"; then
  echo "error: a path of this Mac is in the library" >&2; exit 1
fi

NEW="$(shasum -a 256 "$WORK/out/libtinyasr.a" | cut -d' ' -f1)"
echo "built  sha256 $NEW"
echo "       $(stat -f %z "$WORK/out/libtinyasr.a") bytes, $(wc -l <"$WORK/exports" | tr -d ' ') functions"
if [ "$MODE" = "--verify" ]; then
  OLD="$(shasum -a 256 "$FRAMEWORK/macos-arm64/libtinyasr.a" | cut -d' ' -f1)"
  echo "stored sha256 $OLD"
  [ "$NEW" = "$OLD" ] || { echo "DIFFERENT" >&2; exit 1; }
  echo "IDENTICAL"
  exit 0
fi
rm -rf "$FRAMEWORK"
xcodebuild -create-xcframework -library "$WORK/out/libtinyasr.a" -output "$FRAMEWORK" >/dev/null
echo "wrote $FRAMEWORK"
