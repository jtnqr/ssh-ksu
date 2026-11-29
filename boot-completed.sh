#!/system/bin/sh
# boot-completed.sh — Executed by KernelSU once sys.boot_completed=1 (non-blocking).
# Purpose:
#   - Generate RSA 4096 host key if missing (no boot timeout here).
#   - Watchdog: ensure sshd is still running after full boot.

MODDIR="${0%/*}"
# shellcheck source=etc/common.sh
. "$MODDIR/etc/common.sh"

# Generate RSA 4096 host key if still missing
if [ ! -f "$SSH_DIR/ssh_host_rsa_key" ]; then
    log "[ssh-ksu] boot-completed: generating RSA 4096 host key..."
    generate_host_key rsa "$SSH_DIR/ssh_host_rsa_key" "-b 4096"
    log "[ssh-ksu] boot-completed: RSA host key generated."
fi

# Watchdog: allow service.sh to settle before checking daemon health
sleep 10

if ! is_sshd_running; then
    rm -f "$SSHD_PID"
    log "[ssh-ksu] boot-completed: sshd not running — starting now."
    launch_sshd_daemon

    if is_sshd_running; then
        log "[ssh-ksu] boot-completed: sshd launched successfully (pid=$(cat "$SSHD_PID" 2>/dev/null))."
    else
        log "[ssh-ksu] boot-completed: sshd launched (pid unknown)."
    fi
else
    log "[ssh-ksu] boot-completed: sshd healthy (pid=$(cat "$SSHD_PID" 2>/dev/null))."
fi
