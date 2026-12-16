#!/usr/bin/env bash
# =============================================================================
#  build.sh — Cross-compile static OpenSSH + Unix tools using musl libc
#
#  Why musl instead of Android NDK / Bionic?
#    Bionic is incomplete: missing recallocarray, broken __sentinel__ headers,
#    no proper utmp/lastlog. musl is full POSIX — no patches, no shims.
#    Statically linked musl binaries run on any 64-bit Android device.
#
#  Usage:
#    bash build/build.sh all          # arm64-v8a + x86_64
#    bash build/build.sh arm64        # arm64-v8a only
#    bash build/build.sh x86_64       # x86_64 only
#    bash build/build.sh clean        # remove build artefacts
#    VERBOSE=1   bash build/build.sh all   # show every compiler line
#    MAKE_JOBS=4 bash build/build.sh all   # limit parallelism
#
#  Host requirements (Linux / WSL2):
#    apt install build-essential make autoconf perl curl xz-utils patch file bison
#    (bison provides the yacc that tmux's configure requires)
# =============================================================================
set -euo pipefail

# ---------------------------------------------------------------------------
# Build behaviour — override on the command line
# ---------------------------------------------------------------------------
VERBOSE="${VERBOSE:-0}"
MAKE_JOBS="${MAKE_JOBS:-$(nproc)}"
MAKE_V=""
if [ "$VERBOSE" = "1" ]; then
    MAKE_V="V=1"
    set -x
fi

# ---------------------------------------------------------------------------
# Directory layout & version pins
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$SCRIPT_DIR/.build"
SRC_DIR="$BUILD_DIR/src"
TC_DIR="$BUILD_DIR/toolchains"
OUT_DIR="$SCRIPT_DIR/out"

# Where the module is installed on device. Any absolute path compiled into a
# binary (login shell, OpenSSH re-exec helpers) must point here: the module
# keeps its binaries in its own dir and mounts nothing into /system.
MODULE_ID="ssh-ksu"
MODULE_INSTALL_DIR="/data/adb/modules/$MODULE_ID"

# shellcheck source=versions.env
. "$SCRIPT_DIR/versions.env"

mkdir -p "$SRC_DIR" "$TC_DIR" "$OUT_DIR"

# ---------------------------------------------------------------------------
# Source URLs
# ---------------------------------------------------------------------------
MUSL_CROSS_BASE="https://github.com/cross-tools/musl-cross/releases/download/${MUSL_CROSS_VERSION}"
OPENSSL_URL="https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz"
OPENSSH_URL="https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/openssh-${OPENSSH_VERSION}.tar.gz"
RSYNC_URL="https://download.samba.org/pub/rsync/src/rsync-${RSYNC_VERSION}.tar.gz"
ZLIB_URL="https://github.com/madler/zlib/releases/download/v${ZLIB_VERSION}/zlib-${ZLIB_VERSION}.tar.gz"
POPT_URL="http://ftp.rpm.org/popt/releases/popt-1.x/popt-${POPT_VERSION}.tar.gz"
NCURSES_URL="https://ftp.gnu.org/pub/gnu/ncurses/ncurses-${NCURSES_VERSION}.tar.gz"
BASH_URL="https://ftp.gnu.org/gnu/bash/bash-${BASH_VERSION}.tar.gz"
LIBEVENT_URL="https://github.com/libevent/libevent/releases/download/release-${LIBEVENT_VERSION}/libevent-${LIBEVENT_VERSION}.tar.gz"
TMUX_URL="https://github.com/tmux/tmux/releases/download/${TMUX_VERSION}/tmux-${TMUX_VERSION}.tar.gz"
HTOP_URL="https://github.com/htop-dev/htop/releases/download/${HTOP_VERSION}/htop-${HTOP_VERSION}.tar.xz"
NANO_URL="https://ftp.gnu.org/pub/gnu/nano/nano-${NANO_VERSION}.tar.gz"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }

strip_bin() {
    "$STRIP" --strip-all \
        --remove-section=.comment \
        --remove-section=.note.gnu.gold-version \
        "$@" 2>/dev/null || true
}

# Fail early and clearly if a host build tool is missing, instead of dying
# half-way through (tmux's configure aborts with a bare "yacc not found").
require_host_tools() {
    local missing=() tool
    for tool in gcc make perl curl tar patch ar ranlib; do
        command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
    done
    if ! command -v yacc >/dev/null 2>&1 && ! command -v bison >/dev/null 2>&1; then
        missing+=("bison/yacc")
    fi
    if [ "${#missing[@]}" -gt 0 ]; then
        log "ERROR: missing host build tool(s): ${missing[*]}" >&2
        log "       Debian/Ubuntu: apt install build-essential make autoconf perl curl xz-utils patch file bison" >&2
        return 1
    fi
}

fetch() {
	local url="$1" dest="$2"
	[ -f "$dest" ] && return 0
	log "Fetching $(basename "$dest")..." >&2
	curl -fL --retry 3 --retry-delay 2 --progress-bar -o "$dest.tmp" "$url" >&2 || {
		rm -f "$dest.tmp"
		return 1
	}
	mv "$dest.tmp" "$dest"
}

# ---------------------------------------------------------------------------
# ABI mappings
# ---------------------------------------------------------------------------
abi_to_triple() {
    case "$1" in
        arm64-v8a) echo "aarch64-unknown-linux-musl" ;;
        x86_64)    echo "x86_64-unknown-linux-musl"  ;;
    esac
}

abi_to_openssl_target() {
    case "$1" in
        arm64-v8a) echo "linux-aarch64" ;;
        x86_64)    echo "linux-x86_64"  ;;
    esac
}

abi_to_tc_tarball() {
    case "$1" in
        arm64-v8a) echo "aarch64-unknown-linux-musl.tar.xz" ;;
        x86_64)    echo "x86_64-unknown-linux-musl.tar.xz"  ;;
    esac
}

# ---------------------------------------------------------------------------
# Toolchain setup (cached after first run)
# ---------------------------------------------------------------------------
setup_toolchain() {
    local ABI="$1"
    local TRIPLE TARBALL TC_BIN
    TRIPLE="$(abi_to_triple "$ABI")"
    TARBALL="$(abi_to_tc_tarball "$ABI")"
    TC_BIN="$TC_DIR/${TRIPLE}/bin"

    if [ ! -d "$TC_BIN" ]; then
        local DEST_TAR="$TC_DIR/$TARBALL"
        fetch "${MUSL_CROSS_BASE}/${TARBALL}" "$DEST_TAR" >&2
        log "Extracting musl toolchain ${MUSL_CROSS_VERSION} for $ABI (~75MB, once only)..." >&2
        tar -xf "$DEST_TAR" -C "$TC_DIR" >&2
    fi

    bash "$SCRIPT_DIR/patch-musl.sh" "$TRIPLE" "$TC_BIN" "$SRC_DIR" "$TC_DIR"
    echo "$TC_BIN"
}

# ---------------------------------------------------------------------------
# Fetch all source tarballs up-front
# ---------------------------------------------------------------------------
fetch_sources() {
    echo "=== Fetching sources ==="
    fetch "$OPENSSL_URL"  "$SRC_DIR/openssl-${OPENSSL_VERSION}.tar.gz"
    fetch "$OPENSSH_URL"  "$SRC_DIR/openssh-${OPENSSH_VERSION}.tar.gz"
    fetch "$RSYNC_URL"    "$SRC_DIR/rsync-${RSYNC_VERSION}.tar.gz"
    fetch "$ZLIB_URL"     "$SRC_DIR/zlib-${ZLIB_VERSION}.tar.gz"
    fetch "$POPT_URL"     "$SRC_DIR/popt-${POPT_VERSION}.tar.gz"
    fetch "$NCURSES_URL"  "$SRC_DIR/ncurses-${NCURSES_VERSION}.tar.gz"
    fetch "$BASH_URL"     "$SRC_DIR/bash-${BASH_VERSION}.tar.gz"
    fetch "$LIBEVENT_URL" "$SRC_DIR/libevent-${LIBEVENT_VERSION}.tar.gz"
    fetch "$TMUX_URL"     "$SRC_DIR/tmux-${TMUX_VERSION}.tar.gz"
    fetch "$HTOP_URL"     "$SRC_DIR/htop-${HTOP_VERSION}.tar.xz"
    fetch "$NANO_URL"     "$SRC_DIR/nano-${NANO_VERSION}.tar.gz"
    echo ""
}

# =============================================================================
#  BUILD FUNCTION — called once per ABI
# =============================================================================
build_for_abi() {
	local ABI="$1"
	local TRIPLE OPENSSL_TARGET TC_BIN
	TRIPLE="$(abi_to_triple "$ABI")"
	OPENSSL_TARGET="$(abi_to_openssl_target "$ABI")"
	TC_BIN="$(setup_toolchain "$ABI")"

	local WORK_DIR="$BUILD_DIR/$ABI"
	local OPENSSL_INST="$WORK_DIR/openssl-install"
	mkdir -p "$WORK_DIR" "$OPENSSL_INST" "$OUT_DIR/$ABI"

	# -- Toolchain exports ---------------------------------------------------
	# TC_BIN is on PATH so tools can be referenced by basename.
	# Do NOT export CROSS_COMPILE to the shell environment: OpenSSL's Configure
	# writes CC=$(CROSS_COMPILE)${CC} into the Makefile, so if both are set
	# the result is double-prefixed (e.g. aarch64-...-aarch64-...-gcc).
	# CROSS_COMPILE is passed only via --cross-compile-prefix to perl Configure.
    # If ccache is installed, wrap the cross-compilers for faster rebuilds.
    local CROSS_COMPILE_PFX="${TRIPLE}-"
    if command -v ccache >/dev/null 2>&1; then
        local CCACHE_WRAP_DIR="$WORK_DIR/ccache-wrappers"
        mkdir -p "$CCACHE_WRAP_DIR"
        for TOOL in gcc g++ cpp; do
            cat > "$CCACHE_WRAP_DIR/${CROSS_COMPILE_PFX}${TOOL}" <<EOF
#!/bin/sh
exec ccache "$TC_BIN/${CROSS_COMPILE_PFX}${TOOL}" "\$@"
EOF
            chmod +x "$CCACHE_WRAP_DIR/${CROSS_COMPILE_PFX}${TOOL}"
        done
        export PATH="$CCACHE_WRAP_DIR:$TC_BIN:$PATH"
    else
        export PATH="$TC_BIN:$PATH"
    fi
    export CC="${CROSS_COMPILE_PFX}gcc"
    export CXX="${CROSS_COMPILE_PFX}g++"
    export AR="${CROSS_COMPILE_PFX}ar"
    export RANLIB="${CROSS_COMPILE_PFX}ranlib"
    export STRIP="${CROSS_COMPILE_PFX}strip"
    export NM="${CROSS_COMPILE_PFX}nm"

	# -- ABI-specific CPU flags & shared size/hardening flags ----------------
	# arm64: +crypto implies +aes+sha2 for hardware-accelerated crypto;
	# omit -mtune so GCC 16 uses generic modern ARM64 scheduling.
	local ABI_CFLAGS
	case "$ABI" in
	arm64-v8a) ABI_CFLAGS="-march=armv8-a+crypto" ;;
	x86_64) ABI_CFLAGS="-march=x86-64" ;;
	esac
	local OPT_CFLAGS="-Os -ffunction-sections -fdata-sections -fno-unwind-tables -fno-asynchronous-unwind-tables -fstack-protector-strong"
	local SPEED_CFLAGS="-O2 -ffunction-sections -fdata-sections -fno-unwind-tables -fno-asynchronous-unwind-tables -fstack-protector-strong"
	local OPT_LDFLAGS="-static -Wl,--gc-sections -Wl,--as-needed -Wl,-z,noexecstack"
	export OPT_CFLAGS SPEED_CFLAGS OPT_LDFLAGS

	echo ""
	echo "╔══════════════════════════════════════════════════════════════╗"
	echo "║  ABI: $ABI  ($TRIPLE)"
	echo "║  CC:  $CC"
	echo "║  Arch flags: $ABI_CFLAGS"
	echo "║  Jobs: $MAKE_JOBS  Verbose: $VERBOSE"
	echo "╚══════════════════════════════════════════════════════════════╝"

	build_openssl "$ABI" "$WORK_DIR" "$OPENSSL_INST" "$OPENSSL_TARGET" "$ABI_CFLAGS" "$CROSS_COMPILE_PFX"
    OPENSSL_LIBDIR="$(find "$OPENSSL_INST" -name "libcrypto.a" -printf '%h' -quit)"
    local ZLIB_INST="$WORK_DIR/zlib-install"
	local POPT_INST="$WORK_DIR/popt-install"
	local NCURSES_INST="$WORK_DIR/ncurses-install"
	local LIBEVENT_INST="$WORK_DIR/libevent-install"
    build_zlib "$ABI" "$WORK_DIR" "$ZLIB_INST" "$ABI_CFLAGS"
	build_popt "$ABI" "$WORK_DIR" "$POPT_INST" "$ABI_CFLAGS"
	build_ncurses "$ABI" "$WORK_DIR" "$NCURSES_INST" "$ABI_CFLAGS"
    build_openssh "$ABI" "$WORK_DIR" "$OPENSSL_INST" "$OPENSSL_LIBDIR" "$ZLIB_INST" "$ABI_CFLAGS"
    build_rsync   "$ABI" "$WORK_DIR" "$POPT_INST" "$ABI_CFLAGS"
    build_bash    "$ABI" "$WORK_DIR" "$NCURSES_INST" "$ABI_CFLAGS"
    build_nano    "$ABI" "$WORK_DIR" "$NCURSES_INST" "$ABI_CFLAGS"
    build_htop    "$ABI" "$WORK_DIR" "$NCURSES_INST" "$ABI_CFLAGS"
    build_libevent "$ABI" "$WORK_DIR" "$LIBEVENT_INST" "$ABI_CFLAGS"
    build_tmux    "$ABI" "$WORK_DIR" "$NCURSES_INST" "$LIBEVENT_INST" "$ABI_CFLAGS"

	echo ""
	log "All binaries for $ABI:"
	ls -lh "$OUT_DIR/$ABI/"
}

# =============================================================================
#  OpenSSL (static libcrypto + libssl)
# =============================================================================
build_openssl() {
	local ABI="$1" WORK_DIR="$2" OPENSSL_INST="$3" OPENSSL_TARGET="$4" ABI_CFLAGS="$5" CROSS_PFX="$6"
	local OPENSSL_SRC="$WORK_DIR/openssl-${OPENSSL_VERSION}"

	if [ -f "$OPENSSL_INST/lib/libcrypto.a" ]; then
		log "[OPENSSL] Already built — skipping. (rm $OPENSSL_INST to rebuild)"
		return 0
	fi

	[ -d "$OPENSSL_SRC" ] || tar -xf "$SRC_DIR/openssl-${OPENSSL_VERSION}.tar.gz" -C "$WORK_DIR"

	log "[OPENSSL] Configuring $OPENSSL_TARGET..."
	cd "$OPENSSL_SRC"

	# Pass --cross-compile-prefix instead of exporting CROSS_COMPILE env var.
	# This prevents the double-prefix bug where the Makefile generates:
	#   CC=$(CROSS_COMPILE)${CC}  ->  aarch64-...-aarch64-...-gcc
	# Run Configure in a subshell so unsetting cross-tool vars never touches
	# the parent shell — no save/restore needed, failure-safe by design.
	( unset CC CXX AR RANLIB NM CROSS_COMPILE
      perl Configure \
          "$OPENSSL_TARGET" \
          --cross-compile-prefix="$CROSS_PFX" \
          ${ABI_CFLAGS} \
          -Os \
          -ffunction-sections \
          -fdata-sections \
          -fno-unwind-tables \
          -fno-asynchronous-unwind-tables \
          no-shared       \
          no-tests        \
          no-ui-console   \
          no-comp         \
          no-dso          \
          no-err          \
          no-legacy       \
          no-quic         \
          no-dtls         \
          no-tls1         \
          no-tls1_1       \
          no-tls1_2       \
          no-tls1_3       \
          no-cms          \
          no-ocsp         \
          no-ts           \
          no-srp          \
          no-ct           \
          no-gost         \
          no-sm2          \
          no-sm3          \
          no-sm4          \
          no-aria         \
          no-whirlpool    \
          no-rmd160       \
          no-mdc2         \
          no-md2          \
          no-md4          \
          no-async        \
          no-http         \
          no-cmp          \
          no-nextprotoneg \
          no-psk          \
          no-camellia     \
          no-cast         \
          no-idea         \
          no-seed         \
          no-bf           \
          no-rc2          \
          no-rc4          \
          no-rc5          \
          --prefix="$OPENSSL_INST" \
          --openssldir="$OPENSSL_INST/ssl"
    )

	log "[OPENSSL] Building static libs (jobs=$MAKE_JOBS)..."
	make -j"$MAKE_JOBS" $MAKE_V build_libs
	make $MAKE_V install_dev

	OPENSSL_LIBDIR="$(find "$OPENSSL_INST" -name "libcrypto.a" -printf '%h' -quit)"
    log "[OPENSSL] libcrypto.a: $(du -sh "$OPENSSL_LIBDIR/libcrypto.a" | cut -f1)"
	cd "$SCRIPT_DIR"
}

# =============================================================================
#  zlib (static libz)
# =============================================================================
build_zlib() {
    local ABI="$1" WORK_DIR="$2" ZLIB_INST="$3" ABI_CFLAGS="$4"

    if [ -f "$ZLIB_INST/lib/libz.a" ]; then
        log "[ZLIB]   Already built — skipping."
        return 0
    fi

    local ZLIB_SRC="$WORK_DIR/zlib-${ZLIB_VERSION}"
    [ -d "$ZLIB_SRC" ] || tar -xf "$SRC_DIR/zlib-${ZLIB_VERSION}.tar.gz" -C "$WORK_DIR"

    log "[ZLIB]   Configuring..."
    cd "$ZLIB_SRC"

    # zlib's configure doesn't support --host; use env vars instead
    # -O2 (SPEED_CFLAGS) keeps deflate/inflate fast for SSH/rsync compression
    CFLAGS="${ABI_CFLAGS} ${SPEED_CFLAGS}" \
    LDFLAGS="-static" \
    ./configure \
        --prefix="$ZLIB_INST" \
        --static

    log "[ZLIB]   Building..."
    make -j"$MAKE_JOBS" $MAKE_V

    make $MAKE_V install

    log "[ZLIB]   libz.a: $(du -sh "$ZLIB_INST/lib/libz.a" | cut -f1)"
    cd "$SCRIPT_DIR"
}

# =============================================================================
#  popt (static libpopt, for rsync)
# =============================================================================
build_popt() {
    local ABI="$1" WORK_DIR="$2" POPT_INST="$3" ABI_CFLAGS="$4"
    local TRIPLE
    TRIPLE="$(abi_to_triple "$ABI")"

    if [ -f "$POPT_INST/lib/libpopt.a" ]; then
        log "[POPT]   Already built — skipping."
        return 0
    fi

    local POPT_SRC="$WORK_DIR/popt-${POPT_VERSION}"
    [ -d "$POPT_SRC" ] || tar -xf "$SRC_DIR/popt-${POPT_VERSION}.tar.gz" -C "$WORK_DIR"

    log "[POPT]   Configuring for $TRIPLE..."
    cd "$POPT_SRC"

    CFLAGS="${ABI_CFLAGS} ${OPT_CFLAGS}" \
    LDFLAGS="-static" \
    ./configure \
        -C \
        --host="$TRIPLE" \
        --build="$(gcc -dumpmachine)" \
        --prefix="$POPT_INST" \
        --disable-shared \
        --enable-static \
        --disable-nls

    make -j"$MAKE_JOBS" $MAKE_V
    make $MAKE_V install

    log "[POPT]   libpopt.a: $(du -sh "$POPT_INST/lib/libpopt.a" | cut -f1)"
    cd "$SCRIPT_DIR"
}

# =============================================================================
#  OpenSSH (sshd + ssh-keygen)
#  musl libc is full POSIX — zero Android patches needed.
# =============================================================================
build_openssh() {
    local ABI="$1" WORK_DIR="$2" OPENSSL_INST="$3" OPENSSL_LIBDIR="$4" ZLIB_INST="$5" ABI_CFLAGS="$6"
	local TRIPLE
	TRIPLE="$(abi_to_triple "$ABI")"

	local OPENSSH_SRC="$WORK_DIR/openssh-${OPENSSH_VERSION}"
	local SSHD_OUT="$OUT_DIR/$ABI/sshd"
	local SSHD_SESSION_OUT="$OUT_DIR/$ABI/sshd-session"
	local SSHD_AUTH_OUT="$OUT_DIR/$ABI/sshd-auth"
	local KEYGEN_OUT="$OUT_DIR/$ABI/ssh-keygen"

	if [ -f "$SSHD_OUT" ] && [ -f "$SSHD_SESSION_OUT" ] && [ -f "$SSHD_AUTH_OUT" ] && [ -f "$KEYGEN_OUT" ]; then
		log "[OPENSSH] Already built — skipping."
		return 0
	fi

	[ -d "$OPENSSH_SRC" ] || tar -xf "$SRC_DIR/openssh-${OPENSSH_VERSION}.tar.gz" -C "$WORK_DIR"

	log "[OPENSSH] Configuring for $TRIPLE..."
	cd "$OPENSSH_SRC"

	# Force bash as the default login shell, ignoring Android's /etc/passwd
	sed -i "s|copy->pw_shell = xstrdup(pw->pw_shell == NULL ? \"\" : pw->pw_shell);|copy->pw_shell = xstrdup(\"$MODULE_INSTALL_DIR/bin/bash\");|" misc.c

	# musl provides full POSIX libc — no stubs, no shims, no ac_cv overrides.
	# -Os:   size-optimised (smaller = faster mmap load on device)
	# -fno-lto is mandatory: GCC 15.x lto-wrapper has an ICE (get_token /
	# opts-common.cc:2175) when multiple parallel static-link jobs run at once.
	# Must be set in CFLAGS *before* ./configure so the feature probe doesn't
	# bake -flto into the generated Makefile.
    local OPENSSH_CFLAGS="${ABI_CFLAGS} \
        ${OPT_CFLAGS} -fno-lto \
        -Wno-deprecated-declarations \
        -DOPENSSL_SUPPRESS_DEPRECATED \
        -I$OPENSSL_INST/include \
        -I$ZLIB_INST/include"
    local OPENSSH_LDFLAGS="-L$OPENSSL_LIBDIR \
        -L$ZLIB_INST/lib \
        ${OPT_LDFLAGS} \
        -fno-lto"
    local OPENSSH_LIBS="-lcrypto -lz"

    # --libexecdir decides where sshd looks for sshd-session and sshd-auth.
    # It must be the module's own bin dir: the daemon re-execs those helpers
    # before it writes its pid file, so a wrong path is a silent startup failure.
    CFLAGS="$OPENSSH_CFLAGS" LDFLAGS="-L. -L./openbsd-compat $OPENSSH_LDFLAGS" \
    ./configure \
        -C \
        --host="$TRIPLE" \
        --build="$(gcc -dumpmachine)" \
        --with-ssl-dir="$OPENSSL_INST" \
		--with-zlib="$ZLIB_INST" \
        --without-pam \
        --without-shadow \
        --without-bsd-auth \
        --without-kerberos5 \
        --without-libedit \
        --without-selinux \
        --without-pie \
        --disable-strip \
        --disable-lastlog \
        --disable-utmp \
        --disable-utmpx \
        --disable-wtmp \
        --disable-wtmpx \
        --disable-pututxline \
        --libexecdir="$MODULE_INSTALL_DIR/bin" \
        --with-privsep-user=root \
        --with-privsep-path=/dev/empty \
        --with-sandbox=no

    log "[OPENSSH] Building sshd, sshd-session, sshd-auth, ssh-keygen (jobs=$MAKE_JOBS)..."
    # Do NOT override CFLAGS here: ./configure already embedded OPENSSH_CFLAGS
    # and appended -fno-strict-aliasing (required by umac.c) plus OpenSSH hardening flags.
    make -j"$MAKE_JOBS" $MAKE_V sshd sshd-session sshd-auth ssh-keygen \
        LDFLAGS="-L. -L./openbsd-compat $OPENSSH_LDFLAGS" \
        LIBS="$OPENSSH_LIBS"

	strip_bin sshd sshd-session sshd-auth ssh-keygen
	cp sshd "$SSHD_OUT"
	cp sshd-session "$SSHD_SESSION_OUT"
	cp sshd-auth "$SSHD_AUTH_OUT"
	cp ssh-keygen "$KEYGEN_OUT"

	log "[OPENSSH] sshd:         $(du -sh "$SSHD_OUT" | cut -f1)"
	log "[OPENSSH] sshd-session: $(du -sh "$SSHD_SESSION_OUT" | cut -f1)"
	log "[OPENSSH] sshd-auth:    $(du -sh "$SSHD_AUTH_OUT" | cut -f1)"
	log "[OPENSSH] ssh-keygen:   $(du -sh "$KEYGEN_OUT" | cut -f1)"
	cd "$SCRIPT_DIR"
}

# =============================================================================
#  rsync
# =============================================================================
build_rsync() {
    local ABI="$1" WORK_DIR="$2" POPT_INST="$3" ABI_CFLAGS="$4"
	local TRIPLE
	TRIPLE="$(abi_to_triple "$ABI")"

	local RSYNC_SRC="$WORK_DIR/rsync-${RSYNC_VERSION}"
	local RSYNC_OUT="$OUT_DIR/$ABI/rsync"

	if [ -f "$RSYNC_OUT" ]; then
		log "[RSYNC]  Already built — skipping."
		return 0
	fi

	[ -d "$RSYNC_SRC" ] || tar -xf "$SRC_DIR/rsync-${RSYNC_VERSION}.tar.gz" -C "$WORK_DIR"

	log "[RSYNC]  Configuring for $TRIPLE..."
	cd "$RSYNC_SRC"

    local RSYNC_CFLAGS="${ABI_CFLAGS} \
        ${SPEED_CFLAGS} \
        -I$POPT_INST/include \
        -I./zlib"
    local RSYNC_LDFLAGS="${OPT_LDFLAGS} -L$POPT_INST/lib"

	CPPFLAGS="-I$POPT_INST/include" \
    LDFLAGS="-L$POPT_INST/lib -static" \
    ./configure \
        -C \
        --host="$TRIPLE" \
        --build="$(gcc -dumpmachine)" \
        --with-included-popt=no \
        --with-included-zlib=yes \
        --disable-acl-support \
        --disable-xattr-support \
        --disable-iconv \
        --disable-idn \
        --disable-md2man \
        --disable-simd \
		--disable-roll-simd \
        --disable-openssl \
        --disable-xxhash \
        --disable-zstd \
        --disable-lz4 \
        rsync_cv_can_hardlink_special=no \
        rsync_cv_can_hardlink_symlink=no

	log "[RSYNC]  Building (jobs=$MAKE_JOBS)..."
    make -j"$MAKE_JOBS" $MAKE_V rsync \
        CFLAGS="$RSYNC_CFLAGS" \
        LDFLAGS="$RSYNC_LDFLAGS"

	strip_bin rsync
	cp rsync "$RSYNC_OUT"

	log "[RSYNC]  rsync: $(du -sh "$RSYNC_OUT" | cut -f1)"
	cd "$SCRIPT_DIR"
}

# =============================================================================
#  ncurses (static libncursesw for bash, nano, htop, tmux)
# =============================================================================
build_ncurses() {
    local ABI="$1" WORK_DIR="$2" NCURSES_INST="$3" ABI_CFLAGS="$4"
    local TRIPLE
    TRIPLE="$(abi_to_triple "$ABI")"

    if [ -f "$NCURSES_INST/lib/libncurses.a" ] || [ -f "$NCURSES_INST/lib/libncursesw.a" ]; then
        log "[NCURSES] Already built — skipping."
        # Ensure non-wide symlinks are present for cached builds
        mkdir -p "$NCURSES_INST/lib" "$NCURSES_INST/include"
        cd "$NCURSES_INST/lib"
        [ -f libncursesw.a ] && ln -sf libncursesw.a libncurses.a
        [ -f libncursesw.a ] && ln -sf libncursesw.a libtinfow.a 2>/dev/null || true
        [ -f libncurses.a ] && ln -sf libncurses.a libtinfo.a 2>/dev/null || true
        cd "$NCURSES_INST/include"
        [ -d ncursesw ] && ln -sf ncursesw ncurses 2>/dev/null || true
        cd "$SCRIPT_DIR"
        return 0
    fi

    local NCURSES_SRC="$WORK_DIR/ncurses-${NCURSES_VERSION}"
    [ -d "$NCURSES_SRC" ] || tar -xf "$SRC_DIR/ncurses-${NCURSES_VERSION}.tar.gz" -C "$WORK_DIR"

    log "[NCURSES] Configuring for $TRIPLE..."
    cd "$NCURSES_SRC"

    CFLAGS="${ABI_CFLAGS} ${OPT_CFLAGS}" \
    LDFLAGS="-static" \
    ./configure \
        -C \
        --host="$TRIPLE" \
        --build="$(gcc -dumpmachine)" \
        --prefix="$NCURSES_INST" \
        --disable-shared \
        --enable-static \
        --without-ada \
        --without-tests \
        --without-debug \
        --without-cxx-binding \
        --without-progs \
        --enable-widec \
        --with-normal \
        --enable-pc-files \
        --with-pkg-config-libdir="$NCURSES_INST/lib/pkgconfig" \
        --with-fallbacks="xterm,xterm-256color,screen,screen-256color,linux,vt100"

    log "[NCURSES] Building..."
    make -j"$MAKE_JOBS" $MAKE_V
    make $MAKE_V install

    # Create standard non-wide symlinks so configure scripts can find them
    cd "$NCURSES_INST/lib"
    [ -f libncursesw.a ] && ln -sf libncursesw.a libncurses.a
    [ -f libncursesw.a ] && ln -sf libncursesw.a libtinfow.a 2>/dev/null || true
    [ -f libncurses.a ] && ln -sf libncurses.a libtinfo.a 2>/dev/null || true
    
    cd "$NCURSES_INST/include"
    [ -d ncursesw ] && ln -sf ncursesw ncurses 2>/dev/null || true

    log "[NCURSES] libncursesw.a: $(du -sh "$NCURSES_INST/lib/libncursesw.a" | cut -f1)"
    cd "$SCRIPT_DIR"
}

# =============================================================================
#  bash (interactive login shell for SSH sessions)
#  --without-bash-malloc: Android's /proc/sys/vm layout makes sbrk unreliable;
#  using the system allocator (musl's) is safer and smaller.
#  --disable-nls: strips locale/gettext deps, ~200 KB saving.
#  --with-curses: links static libncursesw for readline/terminfo support.
# =============================================================================
build_bash() {
	local ABI="$1" WORK_DIR="$2" NCURSES_INST="$3" ABI_CFLAGS="$4"
	local TRIPLE
	TRIPLE="$(abi_to_triple "$ABI")"

	local BASH_SRC="$WORK_DIR/bash-${BASH_VERSION}"
	local BASH_OUT="$OUT_DIR/$ABI/bash"

	if [ -f "$BASH_OUT" ]; then
		log "[BASH]   Already built — skipping."
		return 0
	fi

	[ -d "$BASH_SRC" ] || tar -xf "$SRC_DIR/bash-${BASH_VERSION}.tar.gz" -C "$WORK_DIR"

	log "[BASH]   Configuring for $TRIPLE with curses..."
	cd "$BASH_SRC"

	CFLAGS="${ABI_CFLAGS} ${OPT_CFLAGS} -std=gnu89 -Wno-implicit-function-declaration -Wno-int-conversion -Wno-incompatible-pointer-types -I$NCURSES_INST/include -I$NCURSES_INST/include/ncursesw" \
	CC_FOR_BUILD="gcc -std=gnu89 -Wno-implicit-function-declaration -Wno-int-conversion -Wno-incompatible-pointer-types" \
	LDFLAGS="${OPT_LDFLAGS} -L$NCURSES_INST/lib" \
	./configure \
		-C \
		--host="$TRIPLE" \
		--build="$(gcc -dumpmachine)" \
		--without-bash-malloc \
		--disable-nls \
		--disable-rpath \
		--with-curses \
		--prefix=/system

	log "[BASH]   Building (jobs=$MAKE_JOBS)..."
	make -j"$MAKE_JOBS" $MAKE_V

	strip_bin bash
	cp bash "$BASH_OUT"

	log "[BASH]   bash: $(du -sh "$BASH_OUT" | cut -f1)"
	cd "$SCRIPT_DIR"
}

# =============================================================================
#  nano (statically compiled user-friendly text editor)
# =============================================================================
build_nano() {
	local ABI="$1" WORK_DIR="$2" NCURSES_INST="$3" ABI_CFLAGS="$4"
	local TRIPLE="$(abi_to_triple "$ABI")"
	local NANO_SRC="$WORK_DIR/nano-${NANO_VERSION}"
	local NANO_OUT="$OUT_DIR/$ABI/nano"

	if [ -f "$NANO_OUT" ]; then
		log "[NANO]   Already built — skipping."
		return 0
	fi

	[ -d "$NANO_SRC" ] || tar -xf "$SRC_DIR/nano-${NANO_VERSION}.tar.gz" -C "$WORK_DIR"

	log "[NANO]   Configuring for $TRIPLE..."
	cd "$NANO_SRC"

	CFLAGS="${ABI_CFLAGS} ${OPT_CFLAGS} -I$NCURSES_INST/include -I$NCURSES_INST/include/ncursesw" \
	LDFLAGS="${OPT_LDFLAGS} -L$NCURSES_INST/lib" \
	./configure \
		-C \
		--host="$TRIPLE" \
		--build="$(gcc -dumpmachine)" \
		--disable-nls \
		--enable-utf8 \
		--enable-tiny \
		--with-ncursesw \
		--prefix=/system

	log "[NANO]   Building (jobs=$MAKE_JOBS)..."
	make -j"$MAKE_JOBS" $MAKE_V

	strip_bin src/nano
	cp src/nano "$NANO_OUT"

	log "[NANO]   nano: $(du -sh "$NANO_OUT" | cut -f1)"
	cd "$SCRIPT_DIR"
}

# =============================================================================
#  htop (statically compiled interactive process viewer)
# =============================================================================
build_htop() {
	local ABI="$1" WORK_DIR="$2" NCURSES_INST="$3" ABI_CFLAGS="$4"
	local TRIPLE="$(abi_to_triple "$ABI")"
	local HTOP_SRC="$WORK_DIR/htop-${HTOP_VERSION}"
	local HTOP_OUT="$OUT_DIR/$ABI/htop"

	if [ -f "$HTOP_OUT" ]; then
		log "[HTOP]   Already built — skipping."
		return 0
	fi

	[ -d "$HTOP_SRC" ] || tar -xf "$SRC_DIR/htop-${HTOP_VERSION}.tar.xz" -C "$WORK_DIR"

	log "[HTOP]   Configuring for $TRIPLE..."
	cd "$HTOP_SRC"

	CFLAGS="${ABI_CFLAGS} ${OPT_CFLAGS} -I$NCURSES_INST/include -I$NCURSES_INST/include/ncursesw" \
	LDFLAGS="${OPT_LDFLAGS} -L$NCURSES_INST/lib" \
	./configure \
		-C \
		--host="$TRIPLE" \
		--build="$(gcc -dumpmachine)" \
		--disable-shared \
		--enable-static \
		--disable-unicode \
		--prefix=/system

	log "[HTOP]   Building (jobs=$MAKE_JOBS)..."
	make -j"$MAKE_JOBS" $MAKE_V

	strip_bin htop
	cp htop "$HTOP_OUT"

	log "[HTOP]   htop: $(du -sh "$HTOP_OUT" | cut -f1)"
	cd "$SCRIPT_DIR"
}

# =============================================================================
#  libevent (static intermediate dependency for tmux)
# =============================================================================
build_libevent() {
	local ABI="$1" WORK_DIR="$2" LIBEVENT_INST="$3" ABI_CFLAGS="$4"
	local TRIPLE="$(abi_to_triple "$ABI")"
	local LIBEVENT_SRC="$WORK_DIR/libevent-${LIBEVENT_VERSION}"

	if [ -f "$LIBEVENT_INST/lib/libevent.a" ]; then
		log "[LIBEVENT] Already built — skipping."
		return 0
	fi

	[ -d "$LIBEVENT_SRC" ] || tar -xf "$SRC_DIR/libevent-${LIBEVENT_VERSION}.tar.gz" -C "$WORK_DIR"

	log "[LIBEVENT] Configuring for $TRIPLE..."
	cd "$LIBEVENT_SRC"

	CFLAGS="${ABI_CFLAGS} ${OPT_CFLAGS}" \
	LDFLAGS="-static" \
	./configure \
		-C \
		--host="$TRIPLE" \
		--build="$(gcc -dumpmachine)" \
		--prefix="$LIBEVENT_INST" \
		--disable-shared \
		--enable-static \
		--disable-samples \
		--disable-openssl

	log "[LIBEVENT] Building (jobs=$MAKE_JOBS)..."
	make -j"$MAKE_JOBS" $MAKE_V
	make install

	log "[LIBEVENT] libevent.a: $(du -sh "$LIBEVENT_INST/lib/libevent.a" | cut -f1)"
	cd "$SCRIPT_DIR"
}

# =============================================================================
#  tmux (statically compiled terminal multiplexer)
# =============================================================================
build_tmux() {
	local ABI="$1" WORK_DIR="$2" NCURSES_INST="$3" LIBEVENT_INST="$4" ABI_CFLAGS="$5"
	local TRIPLE="$(abi_to_triple "$ABI")"
	local TMUX_SRC="$WORK_DIR/tmux-${TMUX_VERSION}"
	local TMUX_OUT="$OUT_DIR/$ABI/tmux"

	if [ -f "$TMUX_OUT" ]; then
		log "[TMUX]   Already built — skipping."
		return 0
	fi

	[ -d "$TMUX_SRC" ] || tar -xf "$SRC_DIR/tmux-${TMUX_VERSION}.tar.gz" -C "$WORK_DIR"

	log "[TMUX]   Configuring for $TRIPLE..."
	cd "$TMUX_SRC"
	rm -f config.cache

	CFLAGS="${ABI_CFLAGS} ${OPT_CFLAGS} -DHAVE_FORKPTY -I$NCURSES_INST/include -I$NCURSES_INST/include/ncursesw" \
	LDFLAGS="${OPT_LDFLAGS} -L$NCURSES_INST/lib -L$LIBEVENT_INST/lib" \
	LIBEVENT_CFLAGS="-I$LIBEVENT_INST/include" \
	LIBEVENT_LIBS="-L$LIBEVENT_INST/lib -levent" \
	NCURSES_CFLAGS="-I$NCURSES_INST/include -I$NCURSES_INST/include/ncursesw" \
	NCURSES_LIBS="-L$NCURSES_INST/lib -lncursesw" \
	./configure \
		-C \
		--host="$TRIPLE" \
		--build="$(gcc -dumpmachine)" \
		--enable-static \
		--prefix=/system \
		ac_cv_search_forkpty="none required"

	log "[TMUX]   Building (jobs=$MAKE_JOBS)..."
	make -j"$MAKE_JOBS" $MAKE_V

	strip_bin tmux
	cp tmux "$TMUX_OUT"

	log "[TMUX]   tmux: $(du -sh "$TMUX_OUT" | cut -f1)"
	cd "$SCRIPT_DIR"
}

# =============================================================================
#  ENTRY POINT
# =============================================================================
ABIS=()
case "${1:-all}" in
    all|arm64|arm64-v8a|x86_64|compile) require_host_tools || exit 1 ;;
esac
case "${1:-all}" in
all)
    fetch_sources
    ABIS=(arm64-v8a x86_64)
    ;;
arm64|arm64-v8a)
    fetch_sources
    ABIS=(arm64-v8a)
    ;;
x86_64)
    fetch_sources
    ABIS=(x86_64)
    ;;
fetch-sources)
    fetch_sources
    exit 0
    ;;
fetch-toolchain)
    ABI="${2:-arm64-v8a}"
    setup_toolchain "$ABI"
    exit 0
    ;;
compile)
    ABI="${2:-arm64-v8a}"
    build_for_abi "$ABI"
    exit 0
    ;;
clean)
    log "Cleaning build artefacts..."
    [ -d "$BUILD_DIR" ] && chmod -R u+w "$BUILD_DIR" 2>/dev/null || true
    [ -d "$OUT_DIR" ] && chmod -R u+w "$OUT_DIR" 2>/dev/null || true
    rm -rf "$BUILD_DIR/arm64-v8a" "$BUILD_DIR/x86_64" "$OUT_DIR"
    log "Done."
    exit 0
    ;;
cleanall)
    log "Purging all local builds, config caches, and toolchain artifacts..."
    [ -d "$BUILD_DIR" ] && chmod -R u+w "$BUILD_DIR" 2>/dev/null || true
    [ -d "$OUT_DIR" ] && chmod -R u+w "$OUT_DIR" 2>/dev/null || true
    rm -rf "$BUILD_DIR" "$OUT_DIR" config.cache config.status
    if command -v ccache >/dev/null 2>&1; then
        ccache -C
    fi
    log "Done."
    exit 0
    ;;
*)
    echo "Usage: $0 {all|arm64|x86_64|fetch-sources|fetch-toolchain <abi>|compile <abi>|clean|cleanall}"
    exit 1
    ;;
esac

for ABI in "${ABIS[@]}"; do
	build_for_abi "$ABI"
done

echo ""
log "Build complete. Binaries in $OUT_DIR/"
ls -lhR "$OUT_DIR/"
