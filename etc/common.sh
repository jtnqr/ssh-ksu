#!/system/bin/sh
# etc/common.sh — Shared POSIX helpers for ssh-ksu Android lifecycle scripts.
# Sourced by service.sh, boot-completed.sh, and action.sh.

SSH_DIR="${SSH_DIR:-/data/adb/ssh}"
MODULE_DIR="${MODDIR:-/data/adb/modules/ssh-ksu}"
SSHD_BIN="$MODULE_DIR/bin/sshd"
SSHD_SESSION_BIN="$MODULE_DIR/bin/sshd-session"
SSHD_AUTH_BIN="$MODULE_DIR/bin/sshd-auth"
KEYGEN_BIN="$MODULE_DIR/bin/ssh-keygen"
SSHD_SHELL="$MODULE_DIR/bin/bash"
SSHD_HOME="/data/adb/ssh/home"
SSHD_CONFIG="$SSH_DIR/sshd_config"
SSHD_LOG="$SSH_DIR/sshd.log"
SSHD_PID="$SSH_DIR/sshd.pid"

# The log and pid file hold command lines and paths. sshd and the launch
# pipeline can create them world-readable, so force root-only access.
if [ -d "$SSH_DIR" ]; then
    if [ ! -f "$SSHD_LOG" ]; then
        (umask 077 && : > "$SSHD_LOG") 2>/dev/null || true
    fi
    if [ -f "$SSHD_LOG" ]; then
        chmod 600 "$SSHD_LOG" 2>/dev/null || true
    fi
    if [ -f "$SSHD_PID" ]; then
        chmod 600 "$SSHD_PID" 2>/dev/null || true
    fi
fi

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$SSHD_LOG"
}

is_sshd_running() {
    [ -f "$SSHD_PID" ] || return 1
    _pid="$(cat "$SSHD_PID" 2>/dev/null)"
    [ -n "$_pid" ] && [ -d "/proc/$_pid" ] && grep -q "sshd" "/proc/$_pid/cmdline" 2>/dev/null
}

# Fail loudly before launching if sshd cannot re-exec its helpers. The paths are
# compiled into the listener, so there is no config override to check.
verify_sshd_helpers() {
    _missing=0
    for _helper in "$SSHD_SESSION_BIN" "$SSHD_AUTH_BIN"; do
        if [ ! -x "$_helper" ]; then
            log "[ssh-ksu] preflight: $_helper is missing or not executable"
            _missing=1
        fi
    done
    return "$_missing"
}

log_sshd_failure() {
    log "[ssh-ksu] sshd failed to start; see $SSHD_LOG"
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

# run_in_etc_ns <tag> <passwd_file> <with_resolv:0|1> <bg:0|1> <cmd> [args...]
run_in_etc_ns() {
    _tag="$1"
    _pw="$2"
    _resolv="$3"
    _bg="$4"
    shift 4

    _bb="$(find_busybox)"
    _ns_script='
        _bb="$1"; _tag="$2"; _pw="$3"; _resolv="$4"; _bg="$5"
        shift 5

        # Escape manager app freezer cgroup when launched from WebUI/Action
        # so CachedAppOptimizer cannot freeze sshd when the manager backgrounds.
        if [ "$_bg" = "1" ]; then
            for _cg in /sys/fs/cgroup/cgroup.procs /sys/fs/cgroup/freezer/cgroup.procs; do
                [ -w "$_cg" ] && { echo "$$" > "$_cg"; } 2>/dev/null && break
            done
        fi

        # A new mount namespace can still inherit shared mount propagation.
        if [ -n "$_bb" ]; then
            "$_bb" mount --make-rprivate /
        else
            mount --make-rprivate /
        fi || {
            echo "$_tag: cannot isolate mount propagation" >&2
            exit 1
        }

        mkdir -p /dev/etc /dev/etc_upper /dev/etc_work
        cp -f "$_pw" /dev/etc_upper/passwd 2>/dev/null
        if [ "$_resolv" = "1" ]; then
            printf "nameserver 8.8.8.8\nnameserver 1.1.1.1\n" > /dev/etc_upper/resolv.conf
        fi

        if mount -t overlay overlay -o lowerdir=/system/etc,upperdir=/dev/etc_upper,workdir=/dev/etc_work /system/etc 2>/dev/null; then
            :
        else
            mount -t tmpfs tmpfs /dev/etc
            cp -d -R /system/etc/* /dev/etc/ 2>/dev/null
            cp -f "$_pw" /dev/etc/passwd 2>/dev/null
            if [ "$_resolv" = "1" ]; then
                printf "nameserver 8.8.8.8\nnameserver 1.1.1.1\n" > /dev/etc/resolv.conf
            fi
            mount --bind /dev/etc /system/etc
        fi

        "$@" 2>&1 | while read -r line; do
            echo "[$(date "+%Y-%m-%d %H:%M:%S")] $line"
        done
    '

    if [ "$_bg" = "1" ]; then
        unshare -m sh -c "$_ns_script" _ "$_bb" "$_tag" "$_pw" "$_resolv" "$_bg" "$@" </dev/null >> "$SSHD_LOG" 2>&1 &
    else
        unshare -m sh -c "$_ns_script" _ "$_bb" "$_tag" "$_pw" "$_resolv" "$_bg" "$@" >> "$SSHD_LOG" 2>&1
    fi
}

generate_host_key() {
    _type="$1"
    _path="$2"
    _extra_args="${3:-}"
    [ -f "$_path" ] && return 0

    _tmp_pw="$SSH_DIR/passwd.tmp.$$"
    write_musl_passwd "$_tmp_pw"

    # shellcheck disable=SC2086
    HOME="$SSHD_HOME" USER=root run_in_etc_ns ssh-keygen "$_tmp_pw" 0 0 \
        "$KEYGEN_BIN" -q -t "$_type" $_extra_args -f "$_path" -N ''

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
    write_musl_passwd "$SSH_DIR/passwd"

    # sshd re-execs sshd-session/sshd-auth before writing its pid file, so a
    # missing helper has to be reported here, not inferred from a missing pid.
    if ! verify_sshd_helpers; then
        set_module_status Stopped
        return 1
    fi

    mkdir -p /dev/empty
    chown 0:0 /dev/empty 2>/dev/null
    chmod 700 /dev/empty 2>/dev/null

    run_in_etc_ns sshd "$SSH_DIR/passwd" 1 1 \
        "$SSHD_BIN" -f "$SSHD_CONFIG" -D -e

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

    if is_sshd_running; then
        # sshd creates the pid file itself (mode 644); tighten it after launch.
        chmod 600 "$SSHD_PID" 2>/dev/null || true
        set_module_status Running
        return 0
    fi

    set_module_status Stopped
    return 1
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
