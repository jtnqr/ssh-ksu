#!/usr/bin/env bash
# =============================================================================
# patch-musl.sh — Apply patches in build/patches/musl-<ver>/ to prebuilt libc.a
# =============================================================================
# Usage: bash build/patch-musl.sh <triple> <tc_bin> <src_dir> <tc_dir>
#
# Discovers *.patch files under build/patches/musl-${MUSL_VERSION}/, applies
# them to the upstream musl source tree, recompiles only the modified .c files,
# replaces the corresponding .o members in libc.a, and verifies each member.
# Exits 0 immediately (no-op) if no patches exist for MUSL_VERSION.
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=versions.env
. "$SCRIPT_DIR/versions.env"

TRIPLE="$1"
TC_BIN="$2"
SRC_DIR="$3"
TC_DIR="$4"

PATCH_SUBDIR="$SCRIPT_DIR/patches/musl-${MUSL_VERSION}"
shopt -s nullglob
PATCHES=("$PATCH_SUBDIR"/*.patch)
shopt -u nullglob

[ "${#PATCHES[@]}" -eq 0 ] && exit 0

PATCH_HASH="$(cat "${PATCHES[@]}" | sha256sum | awk '{print substr($1,1,12)}')"
STAMP="$TC_DIR/${TRIPLE}/.musl-${MUSL_VERSION}-${PATCH_HASH}.patched"
[ -f "$STAMP" ] && exit 0

MUSL_TAR="$SRC_DIR/musl-${MUSL_VERSION}.tar.gz"
MUSL_URL="https://musl.libc.org/releases/musl-${MUSL_VERSION}.tar.gz"
LIBC_A="$TC_DIR/${TRIPLE}/${TRIPLE}/sysroot/usr/lib/libc.a"

log() { printf '[%s] [MUSL]   %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }

if [ ! -f "$MUSL_TAR" ]; then
    log "Fetching musl-${MUSL_VERSION}.tar.gz..."
    curl -fL --progress-bar -o "$MUSL_TAR.tmp" "$MUSL_URL" >&2 || {
        rm -f "$MUSL_TAR.tmp"
        exit 1
    }
    mv "$MUSL_TAR.tmp" "$MUSL_TAR"
fi

# musl-cross tarballs unpack read-only (0555 dirs / 0444 files).
chmod u+w "$(dirname "$TC_BIN")" "$(dirname "$LIBC_A")" "$LIBC_A"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

tar -xf "$MUSL_TAR" -C "$TMP_DIR"
MUSL_SRC="$TMP_DIR/musl-${MUSL_VERSION}"

# Collect unique modified C source paths across all patches.
MODIFIED_SRCS=()
for P in "${PATCHES[@]}"; do
    log "Applying $(basename "$P")..."
    patch -d "$MUSL_SRC" -p1 < "$P" >&2
    while IFS= read -r rel; do
        [ -n "$rel" ] && MODIFIED_SRCS+=("$rel")
    done < <(awk '/^\+\+\+ b\/.*\.c$/ { sub(/^\+\+\+ b\//, ""); print }' "$P")
done

# Deduplicate source list
mapfile -t UNIQUE_SRCS < <(printf '%s\n' "${MODIFIED_SRCS[@]}" | sort -u)
if [ "${#UNIQUE_SRCS[@]}" -eq 0 ]; then
    log "ERROR: patches modified no .c files."
    exit 1
fi

for SRC in "${UNIQUE_SRCS[@]}"; do
    OBJ_NAME="$(basename "${SRC%.c}.o")"
    OBJ_OUT="$TMP_DIR/$OBJ_NAME"
    log "Compiling $SRC -> $OBJ_NAME..."
    "$TC_BIN/${TRIPLE}-gcc" -c "$MUSL_SRC/$SRC" -o "$OBJ_OUT" \
        -Os -pipe -fomit-frame-pointer -fno-unwind-tables -fno-asynchronous-unwind-tables \
        -ffunction-sections -fdata-sections -D_XOPEN_SOURCE=700 \
        -I "$MUSL_SRC/src/include" -I "$MUSL_SRC/src/internal" >&2
    "$TC_BIN/${TRIPLE}-ar" r "$LIBC_A" "$OBJ_OUT" >&2
    "$TC_BIN/${TRIPLE}-ranlib" "$LIBC_A" >&2
    "$TC_BIN/${TRIPLE}-ar" p "$LIBC_A" "$OBJ_NAME" | cmp -s - "$OBJ_OUT"
    log "Replaced $OBJ_NAME in libc.a ($("$TC_BIN/${TRIPLE}-ar" tv "$LIBC_A" | awk -v o="$OBJ_NAME" '$NF==o{print $3" bytes"}'))"
done

touch "$STAMP"
