#!/system/bin/sh
# service.sh — Runs in the background after late_fs_service (non-blocking).
# Purpose: generate Ed25519 host key if needed, then start sshd.
# SELinux rules are loaded from sepolicy.rule by KernelSU/Magisk.

MODDIR="${0%/*}"
# shellcheck source=etc/common.sh
. "$MODDIR/etc/common.sh"

# Wait for Android boot completion and network stack
until [ "$(getprop sys.boot_completed)" = "1" ]; do
    sleep 1
done
sleep 3

# Guard against duplicate instances
if is_sshd_running; then
    log "[ssh-ksu] sshd already running (pid=$(cat "$SSHD_PID" 2>/dev/null)). Exiting."
    exit 0
fi
rm -f "$SSHD_PID"

# Generate Ed25519 host key if missing (sub-second; safe in service.sh)
generate_host_key ed25519 "$SSH_DIR/ssh_host_ed25519_key"

# Launch sshd inside isolated /system/etc mount namespace
launch_sshd_daemon

if is_sshd_running; then
    log "[ssh-ksu] sshd launched successfully (pid=$(cat "$SSHD_PID" 2>/dev/null))."
else
    log "[ssh-ksu] sshd launched (pid unknown)."
fi

# Magisk does not run boot-completed.sh; generate RSA-4096 key asynchronously
if [ -z "${KSU:-}" ] && [ ! -f "$SSH_DIR/ssh_host_rsa_key" ]; then
    (
        log "[ssh-ksu] service: generating RSA 4096 host key in background..."
        generate_host_key rsa "$SSH_DIR/ssh_host_rsa_key" "-b 4096"
        log "[ssh-ksu] service: RSA host key generated."
    ) &
fi
