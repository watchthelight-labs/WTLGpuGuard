# Changelog

## Unreleased

Not run on hardware yet: the guard and the installer have only been run with stub commands and a fake root folder (`tests/run.sh`).

- The guard and its config now live in `/Library/Application Support/gpu-guard/` (root-owned), not in `/usr/local/bin` and `/usr/local/etc`, which belong to the user on an Intel Mac with Homebrew. `sudo ./install.sh` again upgrades: it moves a 0.1.x config over when root owned it and its folders, removes the old guard and config, and loads the daemon with the new path. `gpu-guard-ok` stays in `/usr/local/bin`.
- The guard sources its config only when root owns it and every folder above it, and rolls back only with a recovery package that root owns (every file in the package, and the folders above it, owned by root, no links, not writable by others). `stage.sh` refuses any other package and prints the `sudo cp -R` line. Before, a process of the user could make the root daemon run its own script at the next boot.
- Root no longer follows links in the user's state folder: it refuses a state folder or `pending.json` that is a link, not the user's or writable by others, writes `ok` and `pending.json` by renaming a new file over the old one, and never writes, copies or chowns by name inside the state folder: each capture is written in a folder only root can reach and handed over by a copy that runs as the user, into a folder the user's own `mkdir` made. A root-owned `ok` stays root-owned (the user can delete it). `ok` and `ok-user` are read only as plain files with one name, owned by the user or root, 200 bytes at most. A dry run with no state folder does not make one. The attempt label is limited to letters, digits, `.`, `_`, `-`.
- An idle boot creates nothing, and a missing `~/.cache` is made as the user, not as root.
- Every diagnostic command (`kextstat`, `ioreg`, `dmesg`, `sysctl`, `shasum`, `find`, `screencapture`) and the recovery `install.sh` run under a time limit, and a capture stops after a budget, so a wedged driver cannot hold back the rollback. `GUARD_CMD_TIMEOUT`, `GUARD_CAPTURE_BUDGET`, `GUARD_INSTALL_TIMEOUT`.
- A dry run no longer deletes your real `ok`, `ok-user` and `rollback-now`, and no longer writes captures or the dialog's answer into the real state folder.
- The dialog text goes to `osascript` as arguments: a quote or backslash in the label no longer breaks the dialog or alters the script. The dialog is closed by its process, not by a pattern that also matched `test-10` for `test-1`.
- `stage.sh` refuses a recovery package that lacks the plugin at `GUARD_PLUGIN`. A rollback boot with nothing to compare the plugin with is `failed-after-rollback`, no longer a pass.
- The screen capture is written into your own capture folder: `screencapture` runs as you and could not write into the root-only folder the other files are collected in, so `screen.png` was lost without a message.
- A recovery package must sit under `GUARD_RECOVERY_ROOT` (default `/Library/Application Support/gpu-guard/recovery`, the folder the README already names), and its check has a time limit and fails closed. `pending.json` is yours, so before it could name any root-owned folder with an `install.sh`.
- The guard refuses to run when the boot time cannot be read (before, an empty boot time made any `ok` text a confirmation). It writes its log only in a root-owned folder that a user cannot rename, and not into a `gpu-guard.log` that is a link or has a second name. `install.sh` removes such names from the log folder. A trailing slash on the log folder name does not skip the check on the folder that holds it.
- The guard tells one boot from another by `kern.bootsessionuuid`, which is made once per boot, and `gpu-guard-ok` writes that id too. Both used `kern.boottime` alone, and that value moves when the clock is corrected. A Good given with `gpu-guard-ok` after such a correction did not count, so a working driver was rolled back, and a second run of the guard in the same boot took it for an earlier one. Without an id on both sides the boot times have to agree within 10 seconds.
- The README clone step says `cd WTLGpuGuard`.

## 0.1.1

- The guard reads the driver's own display verdict (an IORegistry property, NullMoth's `nvrm-boot-hold` by default):
  a staged boot whose display did not arm by login rolls back at once instead of waiting out the window, and a
  rollback boot without an armed display is `failed-after-rollback`, not a pass. Loaded kexts alone used to count as
  good, which missed a desktop running on software rendering. `HOLD_SERVICE`, `HOLD_PROP`, `HOLD_ARMED` in the config.
- The captures include the driver service's string properties (`driver-props.txt`).

## 0.1.0 (2026-10-19)

- First public release. `stage.sh` records a staged driver boot; the `org.watchthelight.gpu-guard` LaunchDaemon waits for login, captures the driver state, asks for a Good (dialog or `gpu-guard-ok`) and, without one, installs the recovery package and restarts once.
- Settings in `/usr/local/etc/gpu-guard.conf`; defaults fit NullMoth's NVIDIA Metal driver.
- Dry run mode (`GPU_GUARD_DRY=1`) that never touches the real attempt.
