# ssh-ksu

[![GitHub Release](https://img.shields.io/github/v/release/jtnqr/ssh-ksu?color=2563eb&label=latest)](https://github.com/jtnqr/ssh-ksu/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/jtnqr/ssh-ksu/total?color=16a34a&label=downloads)](https://github.com/jtnqr/ssh-ksu/releases)
[![Build](https://img.shields.io/github/actions/workflow/status/jtnqr/ssh-ksu/build.yml?label=build)](https://github.com/jtnqr/ssh-ksu/actions/workflows/build.yml)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

Statically compiled OpenSSH server and Unix workstation tools for Android 10+ (`arm64-v8a` and `x86_64`) rooted with KernelSU, APatch, or Magisk, with a built-in WebUI.

Android does not ship an SSH daemon, a standard POSIX `/etc/passwd` layout, or full GNU terminal tools, and running dynamically linked Linux binaries against Bionic breaks across Android versions and ROMs. `ssh-ksu` runs a self-contained root SSH environment directly at boot, without needing Termux or external shared libraries.

It works for manual remote access as well as scripts and AI agents that need a root shell or `rsync`/SFTP over LAN or Tailscale without leaving USB debugging enabled. Password login is disabled by default (`PasswordAuthentication no`), so access is public-key only unless you change `sshd_config`.

## WebUI

Accessible from KernelSU Manager, APatch Manager, or Magisk Manager.

| Dashboard & Quick Connect | Live Logs |
| :---: | :---: |
| <img src="docs/screenshots/dashboard.png" width="320" alt="Dashboard View"> | <img src="docs/screenshots/logs.png" width="320" alt="Live Logs View"> |
| *Service controls, network interfaces, and 1-tap connect command* | *Real-time log viewer with line numbers and pause/clear* |

| Config Editor | Host Keys |
| :---: | :---: |
| <img src="docs/screenshots/config.png" width="320" alt="Config Editor View"> | <img src="docs/screenshots/keys.png" width="320" alt="Host Keys View"> |
| *Edit `sshd_config` and `authorized_keys` directly* | *Host key fingerprints, copy, and key rotation* |

## What's Included

Every binary is cross-compiled and statically linked against `musl libc` with static `OpenSSL`, `zlib`, `ncurses`, `libevent`, and `popt`. Exact upstream versions are pinned in [`build/versions.env`](build/versions.env) and shown live in the WebUI **About & Binaries** card.

- **OpenSSH** (`sshd`, `ssh-keygen`, built-in `internal-sftp`): public-key-only authentication by default, with automatic Ed25519 and RSA-4096 host key generation.
- **OpenSSL**: static cryptography backend used by OpenSSH.
- **rsync**: remote file transfer and sync over SSH without needing ADB.
- **GNU Bash**: default interactive login shell with readline support, replacing Android's minimal `/system/bin/sh`.
- **tmux**: terminal multiplexer (linked with `libevent`) for sessions that survive network drops.
- **htop**: interactive process and system resource monitor (linked with `ncurses`).
- **GNU Nano**: terminal text editor for on-device config edits.

## How It Works

Stock Android lacks `/etc/passwd` and `/etc/resolv.conf`, and SELinux restricts writes to `/system/etc`. `ssh-ksu` handles this in three steps:

1. **Static `musl` compilation**: removes all runtime dependencies on Android's Bionic libc and system shared libraries.
2. **Private mount namespace (`unshare -m` + `--make-rprivate /`)**: runs `sshd` and `ssh-keygen` in an isolated mount namespace so `/system/etc` mounts stay invisible to the rest of Android.
3. **Pre-mount `/etc` staging**: writes `passwd` and `resolv.conf` into the staging directory before mounting OverlayFS (with a `tmpfs` fallback) over `/system/etc`, avoiding post-mount VFS/SELinux write denials.

## Install & Connect

### 1. Download and Flash

Download the universal ZIP from [GitHub Releases](https://github.com/jtnqr/ssh-ksu/releases/latest) (or grab a PR test artifact from GitHub Actions).

- **Manager app**: Open KernelSU, APatch, or Magisk Manager -> **Modules** -> **Install from storage** -> pick `ssh-ksu-*.zip`, then reboot.
- **CLI only (ADB)**:
  ```sh
  adb push ssh-ksu-*.zip /data/local/tmp/
  adb shell "su -c 'ksud module install /data/local/tmp/ssh-ksu-*.zip'"          # KernelSU
  adb shell "su -c 'apd module install /data/local/tmp/ssh-ksu-*.zip'"           # APatch
  adb shell "su -c 'magisk --install-module /data/local/tmp/ssh-ksu-*.zip'"    # Magisk
  adb reboot
  ```

### 2. Add Your Public Key

Password authentication is disabled by default.

- **WebUI**: Open the module WebUI -> **Config** -> `authorized_keys`, paste your `~/.ssh/id_ed25519.pub`, and save.
- **CLI only (ADB)**: Stock `adbd` cannot write directly to `/data/adb`, so pipe into `su -c`:
  ```sh
  adb shell "su -c 'mkdir -p /data/adb/ssh/home/.ssh && cat >> /data/adb/ssh/home/.ssh/authorized_keys && chmod 700 /data/adb/ssh/home /data/adb/ssh/home/.ssh && chmod 600 /data/adb/ssh/home/.ssh/authorized_keys && chown -R 0:0 /data/adb/ssh/home'" < ~/.ssh/id_ed25519.pub
  ```

### 3. Connect

```sh
ssh root@<device-ip> -p 22
```

## Build from Source

No prebuilt binaries are committed to this repository. Release ZIPs are compiled directly from upstream source tarballs using [`build/build.sh`](build/build.sh) and [`.github/workflows/build.yml`](.github/workflows/build.yml).

To compile the static binaries and pack the universal ZIP locally:

```sh
bash build/build.sh all
bash pack.sh --arch all
```

Or run inside Docker using `build/Dockerfile`:

```sh
docker build -t ssh-ksu-builder -f build/Dockerfile .
docker run --rm -v "${PWD}:/workspace" ssh-ksu-builder bash build/build.sh all
bash pack.sh --arch all
```

## License

Distributed under the terms of the GNU General Public License v3.0 (GPL-3.0). See [`LICENSE`](LICENSE) for details.
