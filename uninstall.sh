#!/system/bin/sh
# uninstall.sh — Executed by KernelSU/Magisk when the module is removed.
# Stops sshd and removes runtime PID state while preserving /data/adb/ssh/.
# To wipe keys and config completely: rm -rf /data/adb/ssh

SSH_DIR="/data/adb/ssh"
SSHD_PID="$SSH_DIR/sshd.pid"
SSHD_LOG="$SSH_DIR/sshd.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$SSHD_LOG"
}

if [ -f "$SSHD_PID" ]; then
    PID="$(cat "$SSHD_PID" 2>/dev/null)"
    if [ -n "$PID" ] && [ -d "/proc/$PID" ] && grep -q "sshd" "/proc/$PID/cmdline" 2>/dev/null; then
        kill "$PID" 2>/dev/null
        log "[ssh-ksu] uninstall: stopped sshd (pid=$PID)."
    fi
    rm -f "$SSHD_PID"
fi

pkill sshd 2>/dev/null || true

log "[ssh-ksu] uninstall: module removed. Keys preserved in $SSH_DIR."
