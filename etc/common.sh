#!/system/bin/sh
# etc/common.sh — Shared POSIX helpers for ssh-ksu Android lifecycle scripts.
# Sourced by service.sh, boot-completed.sh, action.sh, and uninstall.sh.

SSH_DIR="/data/adb/ssh"
SSHD_BIN="${MODDIR:-/data/adb/modules/ssh-ksu}/system/bin/sshd"
KEYGEN_BIN="${MODDIR:-/data/adb/modules/ssh-ksu}/system/bin/ssh-keygen"
SSHD_SHELL="/data/adb/modules/ssh-ksu/system/bin/bash"
SSHD_HOME="/data/adb/ssh/home"
SSHD_CONFIG="$SSH_DIR/sshd_config"
SSHD_LOG="$SSH_DIR/sshd.log"
SSHD_PID="$SSH_DIR/sshd.pid"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$SSHD_LOG"
}

is_sshd_running() {
    [ -f "$SSHD_PID" ] || return 1
    _pid="$(cat "$SSHD_PID" 2>/dev/null)"
    [ -n "$_pid" ] && [ -d "/proc/$_pid" ] && grep -q "sshd" "/proc/$_pid/cmdline" 2>/dev/null
}

set_module_status() {
    _state="$1"
    [ -f "${MODDIR:-}/module.prop" ] || return 0
    case "$_state" in
        Running) sed -i 's/Status: Stopped/Status: Running/g' "$MODDIR/module.prop" ;;
        Stopped) sed -i 's/Status: Running/Status: Stopped/g' "$MODDIR/module.prop" ;;
    esac
}

ensure_ssh_home() {
    mkdir -p "$SSHD_HOME/.ssh" "$SSHD_HOME/.tmp"
    chown -R 0:0 "$SSHD_HOME"
    chmod 700 "$SSHD_HOME" "$SSHD_HOME/.ssh" "$SSHD_HOME/.tmp"

    # Legacy migrations
    if [ -f "$SSH_DIR/authorized_keys" ]; then
        mv "$SSH_DIR/authorized_keys" "$SSHD_HOME/.ssh/authorized_keys" 2>/dev/null
    fi
    if [ ! -f "$SSHD_HOME/.ssh/authorized_keys" ]; then
        touch "$SSHD_HOME/.ssh/authorized_keys"
        chmod 600 "$SSHD_HOME/.ssh/authorized_keys"
    fi

    if [ -f "$SSH_DIR/.bash_profile" ]; then
        mv "$SSH_DIR/.bash_profile" "$SSHD_HOME/.bash_profile" 2>/dev/null
    fi
    if [ ! -f "$SSHD_HOME/.bash_profile" ] && [ -f "${MODDIR:-}/etc/profile" ]; then
        cp "$MODDIR/etc/profile" "$SSHD_HOME/.bash_profile"
        chmod 644 "$SSHD_HOME/.bash_profile"
    fi
}

write_musl_passwd() {
    _dest="$1"
    echo "root:x:0:0:root:${SSHD_HOME}:${SSHD_SHELL}" > "$_dest"
    chmod 600 "$_dest" 2>/dev/null || true
}

find_busybox() {
    for _bb in /data/adb/ksu/bin/busybox /data/adb/magisk/busybox /data/adb/ap/bin/busybox; do
        if [ -x "$_bb" ]; then
            printf '%s\n' "$_bb"
            return 0
        fi
    done
    command -v busybox 2>/dev/null || true
}

generate_host_key() {
    _type="$1"
    _path="$2"
    _extra_args="${3:-}"
    [ -f "$_path" ] && return 0

    _tmp_pw="$SSH_DIR/passwd.tmp.$$"
    write_musl_passwd "$_tmp_pw"

    SSH_KSU_BUSYBOX="$(find_busybox)" unshare -m sh -c "
        # A new namespace can still inherit shared mount propagation.
        if [ -n \"\$SSH_KSU_BUSYBOX\" ]; then
            \"\$SSH_KSU_BUSYBOX\" mount --make-rprivate /
        else
            mount --make-rprivate /
        fi || {
            echo 'ssh-keygen: cannot isolate mount propagation' >&2
            exit 1
        }
        mkdir -p /dev/etc /dev/etc_upper /dev/etc_work
        cp -f \"$_tmp_pw\" /dev/etc_upper/passwd 2>/dev/null
        if mount -t overlay overlay -o lowerdir=/system/etc,upperdir=/dev/etc_upper,workdir=/dev/etc_work /system/etc 2>/dev/null; then
            :
        else
            mount -t tmpfs tmpfs /dev/etc
            cp -d -R /system/etc/* /dev/etc/ 2>/dev/null
            cp -f \"$_tmp_pw\" /dev/etc/passwd 2>/dev/null
            mount --bind /dev/etc /system/etc
        fi
        HOME=\"$SSHD_HOME\" USER=root \"$KEYGEN_BIN\" -t \"$_type\" $_extra_args -f \"$_path\" -N '' 2>&1 | while read -r line; do
            echo \"[\$(date '+%Y-%m-%d %H:%M:%S')] \$line\"
        done
    " >> "$SSHD_LOG" 2>&1

    rm -f "$_tmp_pw"
    if [ -f "$_path" ]; then
        chown 0:0 "$_path"
        chmod 600 "$_path"
        chcon u:object_r:system_file:s0 "$_path" 2>/dev/null || true
    fi
    if [ -f "${_path}.pub" ]; then
        chown 0:0 "${_path}.pub"
        chmod 644 "${_path}.pub"
        chcon u:object_r:system_file:s0 "${_path}.pub" 2>/dev/null || true
    fi
}

launch_sshd_daemon() {
    ensure_ssh_home
    set_module_status Running
    write_musl_passwd "$SSH_DIR/passwd"

    SSH_KSU_BUSYBOX="$(find_busybox)" unshare -m sh -c "
        # Keep both the overlay and the tmpfs fallback out of Android's namespace.
        if [ -n \"\$SSH_KSU_BUSYBOX\" ]; then
            \"\$SSH_KSU_BUSYBOX\" mount --make-rprivate /
        else
            mount --make-rprivate /
        fi || {
            echo 'sshd: cannot isolate mount propagation' >&2
            exit 1
        }
        mkdir -p /dev/etc /dev/etc_upper /dev/etc_work
        cp -f \"$SSH_DIR/passwd\" /dev/etc_upper/passwd 2>/dev/null
        echo \"nameserver 8.8.8.8\" > /dev/etc_upper/resolv.conf
        echo \"nameserver 1.1.1.1\" >> /dev/etc_upper/resolv.conf

        if mount -t overlay overlay -o lowerdir=/system/etc,upperdir=/dev/etc_upper,workdir=/dev/etc_work /system/etc 2>/dev/null; then
            :
        else
            mount -t tmpfs tmpfs /dev/etc
            cp -d -R /system/etc/* /dev/etc/ 2>/dev/null
            cp -f \"$SSH_DIR/passwd\" /dev/etc/passwd 2>/dev/null
            echo \"nameserver 8.8.8.8\" > /dev/etc/resolv.conf
            echo \"nameserver 1.1.1.1\" >> /dev/etc/resolv.conf
            mount --bind /dev/etc /system/etc
        fi

        mkdir -p /dev/empty
        chown 0:0 /dev/empty 2>/dev/null
        chmod 700 /dev/empty 2>/dev/null
        exec \"$SSHD_BIN\" -f \"$SSHD_CONFIG\" -D -e 2>&1 | while read -r line; do
            echo \"[\$(date '+%Y-%m-%d %H:%M:%S')] \$line\"
        done
    " >> "$SSHD_LOG" 2>&1 &

    _i=0
    while [ "$_i" -lt 6 ]; do
        [ -f "$SSHD_PID" ] && break
        sleep 0.5
        _i=$((_i + 1))
    done

    if [ ! -f "$SSHD_PID" ]; then
        _pid="$(pgrep -f "$SSHD_BIN" 2>/dev/null | head -1)"
        [ -n "$_pid" ] && echo "$_pid" > "$SSHD_PID"
    fi
}

stop_sshd_daemon() {
    if is_sshd_running; then
        _pid="$(cat "$SSHD_PID" 2>/dev/null)"
        kill "$_pid" 2>/dev/null && sleep 0.2
    fi
    rm -f "$SSHD_PID"
    pkill sshd 2>/dev/null || true
    sleep 0.5
    set_module_status Stopped
}
