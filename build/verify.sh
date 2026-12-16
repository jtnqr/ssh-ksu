#!/usr/bin/env bash
# =============================================================================
# verify.sh — Post-build sanity checks for all static ssh-ksu binaries
# =============================================================================
# Usage: bash verify.sh [arm64|x86_64|all]   (default: arm64)
# Run this after build.sh completes to confirm the output is correct.
# =============================================================================

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="$SCRIPT_DIR/out"
TARGET="${1:-arm64-v8a}"

check_abi() {
    local ABI="$1"
    local BINS=(
        "$OUT_DIR/$ABI/sshd"
        "$OUT_DIR/$ABI/sshd-session"
        "$OUT_DIR/$ABI/sshd-auth"
        "$OUT_DIR/$ABI/ssh-keygen"
        "$OUT_DIR/$ABI/rsync"
        "$OUT_DIR/$ABI/bash"
        "$OUT_DIR/$ABI/nano"
        "$OUT_DIR/$ABI/htop"
        "$OUT_DIR/$ABI/tmux"
    )
    local PASS=0 FAIL=0

    echo ""
    echo "=== Verifying $ABI ==="

    # Files exist
    for BIN in "${BINS[@]}"; do
        if [ -f "$BIN" ]; then
            echo "[PASS] Exists: $(basename "$BIN")"
            PASS=$((PASS+1))
        else
            echo "[FAIL] Missing: $BIN"
            FAIL=$((FAIL+1))
        fi
    done

    # ELF architecture check
    for BIN in "${BINS[@]}"; do
        [ ! -f "$BIN" ] && continue
        INFO="$(file "$BIN")"
        case "$ABI" in
            arm64-v8a)
                if echo "$INFO" | grep -q "ARM aarch64"; then
                    echo "[PASS] Arch=aarch64: $(basename "$BIN")"
                    PASS=$((PASS+1))
                else
                    echo "[FAIL] Wrong arch for $ABI: $INFO"
                    FAIL=$((FAIL+1))
                fi
                ;;
            x86_64)
                if echo "$INFO" | grep -q "x86-64"; then
                    echo "[PASS] Arch=x86_64: $(basename "$BIN")"
                    PASS=$((PASS+1))
                else
                    echo "[FAIL] Wrong arch for $ABI: $INFO"
                    FAIL=$((FAIL+1))
                fi
                ;;
        esac
    done

    # Static linkage check (critical — dynamic bins will fail on device)
    for BIN in "${BINS[@]}"; do
        [ ! -f "$BIN" ] && continue
        if file "$BIN" | grep -q "statically linked"; then
            echo "[PASS] Statically linked: $(basename "$BIN")"
            PASS=$((PASS+1))
        else
            echo "[WARN] NOT statically linked: $(basename "$BIN")"
            echo "       This binary requires shared libs — may fail on device!"
        fi
    done

    # No Termux/non-system RPATH
    for BIN in "${BINS[@]}"; do
        [ ! -f "$BIN" ] && continue
        if readelf -d "$BIN" 2>/dev/null | grep -qiE "(RPATH|RUNPATH)"; then
            RPATH="$(readelf -d "$BIN" | grep -iE "(RPATH|RUNPATH)")"
            if echo "$RPATH" | grep -q "termux\|data/data"; then
                echo "[FAIL] Termux RPATH found in $(basename "$BIN"): $RPATH"
                FAIL=$((FAIL+1))
            else
                echo "[WARN] RPATH present in $(basename "$BIN"): $RPATH"
            fi
        fi
    done

    # File size sanity (binaries should be >100KB after static link)
    for BIN in "${BINS[@]}"; do
        [ ! -f "$BIN" ] && continue
        SIZE="$(stat -c%s "$BIN" 2>/dev/null || stat -f%z "$BIN")"
        if [ "$SIZE" -gt 102400 ]; then
            echo "[PASS] Size OK ($(numfmt --to=iec "$SIZE" 2>/dev/null || echo "${SIZE}B")): $(basename "$BIN")"
            PASS=$((PASS+1))
        else
            echo "[WARN] Binary suspiciously small (${SIZE} bytes): $(basename "$BIN")"
            echo "       May be a stub or incomplete link."
        fi
    done

    # Compiled-in helper paths (module dir, never /system/bin)
    # sshd re-execs these before writing its pid file; a /system/bin default
    # fails with "sshd-session does not exist or is not executable".
    if [ -f "$OUT_DIR/$ABI/sshd" ]; then
        SSHD_BIN_PATH="$OUT_DIR/$ABI/sshd"
        SSHD_STRINGS="$(mktemp)"
        strings "$SSHD_BIN_PATH" > "$SSHD_STRINGS" 2>/dev/null || true
        if grep -qx '/data/adb/modules/ssh-ksu/bin/sshd-session' "$SSHD_STRINGS" \
            && grep -qx '/data/adb/modules/ssh-ksu/bin/sshd-auth' "$SSHD_STRINGS" \
            && ! grep -q '/data/adb/modules/ssh-ksu/system/' "$SSHD_STRINGS" \
            && ! grep -qx '/system/bin/sshd-session' "$SSHD_STRINGS"; then
            echo "[PASS] sshd re-exec paths point at the module dir"
            PASS=$((PASS+1))
        else
            echo "[FAIL] sshd re-exec paths are not the module dir:"
            grep -E 'sshd-session|sshd-auth' "$SSHD_STRINGS" | sed 's/^/       /'
            FAIL=$((FAIL+1))
        fi
        rm -f "$SSHD_STRINGS"
    fi

    echo "---"
    echo "  PASS=$PASS  FAIL=$FAIL"
    [ "$FAIL" -eq 0 ] && echo "  ✓ All checks passed for $ABI" || echo "  ✗ Fix failures before flashing!"
}

case "${TARGET}" in
    arm64|arm64-v8a) check_abi arm64-v8a ;;
    x86_64)          check_abi x86_64 ;;
    all)             check_abi arm64-v8a; check_abi x86_64 ;;
    *)               echo "Usage: $0 [arm64|x86_64|all]"; exit 1 ;;
esac
