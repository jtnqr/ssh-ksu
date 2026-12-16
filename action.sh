#!/system/bin/sh
# action.sh — Manual start/stop/restart CLI and KernelSU/Magisk action handler.

MODDIR="${0%/*}"
# shellcheck source=etc/common.sh
. "$MODDIR/etc/common.sh"

ACTION="${1:-restart}"

start_sshd() {
    if is_sshd_running; then
        log "[ssh-ksu] start requested but sshd already running (pid=$(cat "$SSHD_PID" 2>/dev/null)). Exiting."
        exit 0
    fi
    rm -f "$SSHD_PID"

    if [ ! -f "$SSH_DIR/ssh_host_ed25519_key" ] && [ ! -f "$SSH_DIR/ssh_host_rsa_key" ]; then
        echo "ERROR: No host keys found."
        exit 1
    fi

    if ! launch_sshd_daemon; then
        log_sshd_failure
        echo "ERROR: sshd failed to start. See /data/adb/ssh/sshd.log."
        exit 1
    fi
    log "[ssh-ksu] sshd manually launched via action."
}

case "$ACTION" in
    stop)    stop_sshd_daemon ;;
    start)   start_sshd ;;
    restart) stop_sshd_daemon; start_sshd ;;
esac

# Interactive action button view (when invoked with no arguments)
if [ -z "${1:-}" ]; then
    echo "=========================================================="
    echo "                      SSH-KSU MODULE                      "
    echo "=========================================================="
    echo " This interactive action terminal displays real-time status"
    echo " and details about the SSH-KSU buttons & CLI controls."
    echo ""
    echo " [WebUI] Dashboard Button:"
    echo "   - View real-time Port, PID, Uptime, & Clients."
    echo "   - Live-stream and truncate/clear logs dynamically."
    echo "   - Full editor for sshd_config & authorized_keys."
    echo "   - Key generation tools (RSA-4096 / Ed25519)."
    echo ""
    echo " [Action] Action Button (Terminal):"
    echo "   - Triggered by clicking 'Action' in KernelSU/Magisk."
    echo "   - Automatically performs a safe restart of the server."
    echo ""
    echo " [CLI] Command-Line Usage:"
    echo "   You can run this script directly via root shell:"
    echo "     action.sh start   : Start SSH service"
    echo "     action.sh stop    : Stop SSH service"
    echo "     action.sh restart : Restart SSH service"
    echo "=========================================================="
    echo ""
    echo "Press X or back to close this terminal."
    echo ""
    while true; do
        if is_sshd_running; then
            echo "[+] running  $(date '+%H:%M:%S')"
        else
            echo "[-] stopped  $(date '+%H:%M:%S')"
        fi
        sleep 5
    done
fi
