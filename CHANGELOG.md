# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.3.0] - 2026-12-16

### Security
- Restrict `sshd` log and pid files to root.

### Changed
- Move binaries from `system/bin` to the module directory; nothing is written to `/system`, so no metamodule is needed.
- Update `PATH` and `ksu-status` entries in existing login profiles on upgrade.
- Do not downgrade to 1.2.x after this release: older builds look for their helpers under `/system/bin` again.

### Fixed
- Fix SSH not starting when the module's files are not mounted at `/system/bin` (#2).
- Fix the daemon log reporting a successful start after a failed launch.
- Bump `versionCode` to 7.

## [1.2.2] - 2026-12-10

### Security
- Update OpenSSL to 4.1.1 (fixes CVE-2026-120665).

### Added
- Add APatch root manager support.
- Add KernelSU Modules Portal support with immutable releases.

### Changed
- Update tmux to 3.8a.
- Reduce module ZIP size by 37% (22.8 MB to 14.4 MB) and speed up zlib/rsync transfers.
- Bump `versionCode` to 6.

### Fixed
- Fix `umac-*` MAC corruption on non-AEAD ciphers.
- Fix SSH sessions freezing when started from WebUI or Action after the manager app goes to the background.

## [1.2.1] - 2026-12-05

### Fixed
- Prevent `/system/etc` mounts from leaking out of the SSH namespace and breaking Wi-Fi routing (#1, thanks @lapinpt).
- Add `TMPDIR`/`TMUX_TMPDIR` automatically to existing configs when upgrading from older versions.

### Changed
- Bump `versionCode` to 5.

## [1.2.0] - 2026-11-29

### Security
- Patch `musl 1.2.6` `regcomp` overflow (CVE-2026-107891) during toolchain build.
- Update OpenSSH to 10.6p2 (fixes no-PAM `musl` auth bypass), OpenSSL to 4.1.0, and zlib to 1.4.

### Changed
- Update bundled tools: rsync 3.5.2, tmux 3.8, nano 9.3.
- Rebuild all binaries with `musl-cross` 20261001 (GCC 16.2, musl 1.2.6).
- Refactor module lifecycle scripts onto shared `etc/common.sh` and separate build version pins (`build/versions.env`) and musl patching (`build/patch-musl.sh`).
- Bump `versionCode` to 4.

### Fixed
- Export `TMPDIR` and `TMUX_TMPDIR` in `sshd_config` and `etc/profile` so `tmux` works out of the box on Android.
- Generate RSA-4096 host key in background on Magisk (which does not run `boot-completed.sh`) and fix `sepolicy.rule` compatibility with `magiskpolicy`.

## [1.1.1] - 2026-09-23

### Changed
- Transition module license to GNU General Public License v3.0 (GPL-3.0) to align with bundled GNU utilities (`bash`, `nano`, `rsync`).
- Modularize GitHub Actions CI/CD pipeline into parallel cross-compilation matrix jobs (`arm64-v8a` and `x86_64`) with isolated build steps.
- Stamp `versionCode=3` to verify in-app OTA update checks via KernelSU and Magisk Manager.

### Fixed
- Normalize `$TERM` fallbacks in `etc/profile` to prevent crashes when connecting from modern terminal emulators (Ghostty, Kitty, WezTerm) without installed Android terminfo descriptors.

## [1.1.0] - 2026-09-12

### Added
- Native in-app update checks via `updateJson` endpoint for KernelSU and Magisk Manager.
- Utilitarian AOSP WebUI layout adhering to WCAG AA accessibility standards.
- Dynamic binary version inspection card ("About & Binaries") probing runtime utilities.
- Tap-to-copy interface selection that updates the SSH connection command dynamically.

### Fixed
- Process termination race condition by validating `/proc/$PID/cmdline` against `sshd` rather than directory existence alone.
- SELinux PTY allocation failure by granting `su` domain full permissions over `devpts chr_file`.
- WebUI configuration save corruption by streaming Base64-encoded payloads into `sshd_config` and `authorized_keys`.
- Android WebView crashes by dispatching `android.intent.action.VIEW` intents for external repository links.

## [1.0.1] - 2026-09-08

### Fixed
- Restore missing module packaging paths for `x86_64` compatibility.
- Correct path precedence inside `etc/profile`.

## [1.0.0] - 2026-09-06

### Added
- Initial release of `ssh-ksu` with isolated mount namespace execution (`unshare -m`).
- Statically linked musl toolchain bundling `sshd`, `bash`, `tmux`, `htop`, `nano`, and `rsync`.
- WebUI dashboard for daemon lifecycle management and public key injection.

[Unreleased]: https://github.com/jtnqr/ssh-ksu/compare/v1.3.0...HEAD
[1.3.0]: https://github.com/jtnqr/ssh-ksu/compare/v1.2.2...v1.3.0
[1.2.2]: https://github.com/jtnqr/ssh-ksu/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/jtnqr/ssh-ksu/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/jtnqr/ssh-ksu/compare/v1.1.1...v1.2.0
[1.1.1]: https://github.com/jtnqr/ssh-ksu/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/jtnqr/ssh-ksu/compare/v1.0.1...v1.1.0
[1.0.1]: https://github.com/jtnqr/ssh-ksu/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/jtnqr/ssh-ksu/releases/tag/v1.0.0
