# WTLGpuGuard

Renamed from `gpu-guard` on 2026-10-31; the installed tool is still `gpu-guard`. Old links redirect here.

A boot-time safety net for testing GPU driver builds on macOS. You install a driver build you are not sure about, stage the boot, and restart. After you log in, the guard asks you whether the screen works. If you say Good within the window (180 s by default), the build is kept. If you don't, because the panel is frozen, black, or showing a picture that never changes, the guard saves what the driver was doing, installs the last driver that worked, and restarts the Mac by itself.

I wrote it while testing builds of a fork of NullMoth's NVIDIA Metal driver on a Hackintosh laptop. A bad build there often leaves macOS running fine underneath: you can ssh in, scripts keep going, a screenshot through the compositor even looks correct, but the panel itself shows nothing new. Anything automated that judges the boot from inside the machine gets fooled. So the guard only accepts the word of the person looking at the screen, and treats silence as a failure.

## The flow

1. Install the driver build under test with its own installer.
2. Stage the boot, naming a recovery package (a folder with an `install.sh` that puts the last good driver back):

   ```
   sudo mkdir -p "/Library/Application Support/gpu-guard/recovery"
   sudo cp -R ~/pkgs/driver-2.3.5 "/Library/Application Support/gpu-guard/recovery/"
   ./stage.sh test-07 "driver 2.3.6 rc1" "/Library/Application Support/gpu-guard/recovery/driver-2.3.5"
   ```

   `test-07` is any label you like; it names the capture folders. An optional fourth argument sets the window in seconds.
3. Restart.
4. Log in. The guard captures the driver state and shows a dialog: **Good** or **Roll back now**.
5. Confirm with the dialog's Good button, or run `gpu-guard-ok` from a terminal or over ssh. Result `pass`.
6. No confirmation within the window, the driver kexts not loaded at all, or Roll back now: the guard captures again, runs the recovery package's `install.sh` as root, and restarts. On the next boot it checks that the recovery driver is in place and loaded (`pass-after-rollback`), or leaves a `failed-after-rollback` for you.

The guard restarts the Mac at most once per attempt. A second failure is recorded as `stuck` and left alone.

## Installation

Needs admin rights (the guard is a root LaunchDaemon) and `/usr/bin/python3`, which comes with the Xcode Command Line Tools (`xcode-select --install`). Without them the guard can't read its state file.

```
git clone https://github.com/watchthelight-labs/WTLGpuGuard
cd WTLGpuGuard
sudo ./install.sh
```

Run it from the account that will confirm the boots. It installs:

| Path | What |
|---|---|
| `/Library/Application Support/gpu-guard/guard.sh` | the guard |
| `/usr/local/bin/gpu-guard-ok` | the confirmation command (run by you, not by root) |
| `/Library/LaunchDaemons/org.watchthelight.gpu-guard.plist` | runs the guard at every boot, as root |
| `/Library/Application Support/gpu-guard/gpu-guard.conf` | settings, written from `gpu-guard.conf.example` with `GUARD_USER` set to you (only if it doesn't exist) |

The daemon also runs once right after install. With nothing staged it logs `no pending attempt` and exits. `stage.sh` and `lib.sh` stay in the clone; run `stage.sh` from there.

Upgrading from 0.1.x: finish or clear a pending attempt first (a recovery folder in your home is refused after the upgrade, and the attempt ends as `stuck`). Then run `sudo ./install.sh` again. It moves the old config over when root owns it and its folders (it does not when `/usr/local/etc` belongs to you, as with Homebrew on an Intel Mac; it then writes a fresh one and tells you), deletes `/usr/local/bin/gpu-guard` and the old config, and reloads the daemon with the new path.

The guard also asks the driver itself whether the display came up: after login it reads an IORegistry property of
the driver's service (`HOLD_SERVICE`/`HOLD_PROP`/`HOLD_ARMED` in the config, NullMoth's NVRM `nvrm-boot-hold` =
"display armed" by default). A boot whose kexts loaded but whose display never armed runs on software rendering; the
guard rolls that back at once, and never counts such a rollback boot as good. Set `HOLD_PROP=""` to turn this off.

No password is stored anywhere. `install.sh` is run with `sudo` by you; `stage.sh` and `gpu-guard-ok` run as your normal user and don't need root.

## Configuration

`/Library/Application Support/gpu-guard/gpu-guard.conf` is a shell file that all three scripts read. Only `GUARD_USER` is required. The rest have defaults that fit NullMoth's NVIDIA driver and forks of it:

| Setting | Default | Meaning |
|---|---|---|
| `GUARD_USER` | (set by install.sh) | the account that logs in and confirms |
| `GUARD_STATE_DIR` | `~/.cache/gpu-guard` | `pending.json`, the ok files and the captures |
| `GUARD_LOG_DIR` | `/Users/Shared/gpu-guard` | `gpu-guard.log`. The folder must belong to root and sit in a folder that only root can change or that has the sticky bit (like `/Users/Shared`); the guard writes no log into any other |
| `GUARD_RECOVERY_ROOT` | `/Library/Application Support/gpu-guard/recovery` | the folder every recovery package must be under |
| `GUARD_REPO` | none | a git checkout that must be clean when you stage; its HEAD is recorded |
| `GUARD_PLUGIN` | `Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver` | the user-space driver, relative to `/` and to the recovery package root |
| `GUARD_KEXT` | `nullmoth.NVRMFB` | `kextstat` pattern that means the driver loaded |
| `GUARD_BINARIES` | the plugin plus the NVRM, NVRMFB and NVAccel kexts | files whose sha256 goes into each capture |
| `GUARD_CMD_TIMEOUT`, `GUARD_CAPTURE_BUDGET`, `GUARD_INSTALL_TIMEOUT` | 20, 90, 600 | seconds per diagnostic command, per capture, for the recovery install |
| `GUARD_KEXT_GREP`, `GUARD_SYSCTL_GREP`, `GUARD_DMESG_GREP`, `GUARD_IOREG_CLASS`, `GUARD_IOREG_KEYS` | NVIDIA driver names | filters for the captures |

For another driver, change `GUARD_PLUGIN`, `GUARD_KEXT` and the capture filters. The recovery package has to lay out the plugin at the same relative path, because the rollback boot compares its sha256 with the one installed.

Environment variables for testing: `GPU_GUARD_CONF` (another config file, still checked for ownership), `GPU_GUARD_STATE` (another state folder), `GPU_GUARD_PENDING` (another pending file), `GPU_GUARD_DRY=1` (dry run).

`bash tests/run.sh` runs the host tests (Linux or macOS): stub commands in a temporary `PATH` folder and a fake root folder (`GUARD_ROOT`, `GUARD_TRUST_UID`; these two exist for the tests only).

## Confirming

Two ways, both only count for the current boot:

- the **Good** button in the dialog (it gives up when the window closes, so a click after that does nothing);
- `gpu-guard-ok`, run as your user. It writes `ok-user` with the boot time and the boot id and prints the result a few seconds later.

If you test with someone or something else at the keyboard, such as a second machine over ssh or a coding agent, they run `gpu-guard-ok` only when you tell them the screen works. They should never run it because a log or a screenshot looks fine. That's the whole point of the guard.

## What gets captured

Each attempt gets `<label>-login/` (right after login) and, on a rollback, `<label>-rollback/` in the state folder:

| File | Contents |
|---|---|
| `kextstat.txt` | loaded kexts matching `GUARD_KEXT_GREP` |
| `driver-sums.txt` | short sha256 of each file in `GUARD_BINARIES` |
| `sysctl.txt` | the driver's `debug.*` sysctls |
| `dmesg-driver.txt` | the last 400 matching kernel log lines |
| `ioreg-fb.txt` | the framebuffer's trace and flip properties |
| `windowserver.txt` | whether WindowServer is running |
| `crashes.txt` | crash reports newer than this boot |
| `screen.png` | a screen capture through the compositor (compare it with what you saw). `screencapture` runs as you, so it writes straight into your capture folder |
| `install.log` | the recovery package's install output (rollback only) |
| `skipped.txt` | what the capture left out because its time budget ran out (only if it did) |

`pending.json` keeps the whole history of the attempt: `result`, `reason`, `started_boot`, `started_session`, `auto_reboots`, `recovery_expected`, `recovery_install`. It's plain JSON, so a login script can show it to you. The log is `/Users/Shared/gpu-guard/gpu-guard.log`.

## Dry run

Before trusting it, run it once without the install and the restart, with a short window:

```
cp ~/.cache/gpu-guard/pending.json /tmp/p.json      # after a stage.sh; set "timeout" to 20 in it
GPU_GUARD_DRY=1 GPU_GUARD_PENDING=/tmp/p.json sudo -E "/Library/Application Support/gpu-guard/guard.sh"
```

It shows the dialog. If you let it time out, it writes `rolled-back` into `/tmp/p.json` without installing or restarting. A dry run changes nothing real: without `GPU_GUARD_PENDING` it works on a temporary copy of `pending.json`, and the dialog's answer and the captures go to a temporary folder, so a Good you gave for the real attempt stays.

## Uninstall

```
sudo launchctl bootout system/org.watchthelight.gpu-guard
sudo rm /Library/LaunchDaemons/org.watchthelight.gpu-guard.plist /usr/local/bin/gpu-guard-ok
sudo rm -r "/Library/Application Support/gpu-guard"      # the guard, its config and the recovery packages you copied there
sudo rm -f /usr/local/bin/gpu-guard /usr/local/etc/gpu-guard.conf     # only left over from 0.1.x
rm -rf ~/.cache/gpu-guard /Users/Shared/gpu-guard      # captures and log, if you don't want them
```

## Safety notes

- **The recovery package runs as root.** The guard runs `bash ./install.sh` from the folder recorded in `pending.json`, and that file lives in your user's state folder, so a process of yours could write any path there. The guard therefore runs the package only when everything in it (every file and folder, with no symbolic links) and every folder above it is owned by root and not writable by group or others, and `stage.sh` refuses a package that fails this. The package must also sit under `GUARD_RECOVERY_ROOT` (`/Library/Application Support/gpu-guard/recovery` unless the config says otherwise), because `pending.json` is yours and could otherwise name any root-owned `install.sh` on the Mac. The check itself runs under the time limit too; a check that fails or is cut off counts as not trusted. Copy it with `sudo cp -R` (see the flow above), and not with `cp -p`, which keeps your user as the owner of the files inside. Otherwise the rollback is refused and recorded as `stuck`.
- The config file is sourced by the root daemon. The guard ignores it unless it, and the folders above it, are owned by root and not writable by others (`/Library/Application Support/gpu-guard/` is; `/usr/local/etc` is not on an Intel Mac with Homebrew, which is why 0.1.x files moved).
- Root writes into your state folder only by creating a new file and renaming it into place, so a symbolic link left there is replaced and never followed, and it refuses a state folder or `pending.json` that is a link, belongs to someone else or is writable by others. Root never writes, copies or changes the owner of anything by name inside your folder: it writes each capture in a folder only root can reach and hands it over at the end with a copy that runs as you, into a folder that you made for it. A folder or link you swap in meanwhile only gets files that you could write yourself. It reads `ok` and `ok-user` only when they are plain files with one name, owned by you or root, and takes at most 200 bytes. The attempt label may have only letters, digits, `.`, `_` and `-`. The log folder `/Users/Shared/gpu-guard` must be owned by root (`install.sh` makes it so), and the guard writes no log if a user could rename that folder, or if `gpu-guard.log` is a link or has a second name; `install.sh` removes such names. The guard refuses to run when it cannot read the boot time.
- Every command the guard runs to look at the driver (`kextstat`, `ioreg`, `dmesg`, `sysctl`, `shasum`, `find`, `screencapture`, and the recovery `install.sh`) has a time limit (`GUARD_CMD_TIMEOUT`, 20 s; the recovery install `GUARD_INSTALL_TIMEOUT`, 600 s), and a capture stops after `GUARD_CAPTURE_BUDGET` seconds (90) and lists what it skipped in `skipped.txt`. A wedged driver can slow the rollback, not stop it.
- Test the recovery package by hand before relying on it. If its `install.sh` fails, the guard still restarts, and the rollback boot then reports `failed-after-rollback`.
- The guard waits for your login without a time limit. A boot that never reaches the login window (a panic or a hang before WindowServer) isn't caught on that boot. On the next boot after you power-cycle, the guard sees the unfinished attempt and rolls back after you log in.
- It only restarts once per attempt, so it can't loop.
- The dialog and the screen capture run in your session through `launchctl asuser`. Nothing is sent off the machine.

## Status

Used daily for driver test boots on a Lenovo Legion 5 15IAX10 Hackintosh (RTX 5070 Laptop, macOS 26.7.1 25G241) with a fork of NullMoth's NVIDIA Metal driver. So far it has passed the confirmed boots and rolled back one build with no confirmation on its own; the rollback boot came up on the last good driver (`pass-after-rollback`). Tested on that one machine only.

## How it works

The state machine, the boot-time checks and why each one is there: [docs/HOW-IT-WORKS.md](docs/HOW-IT-WORKS.md). The Wi-Fi counterpart is [WTLWifiGuard](https://github.com/watchthelight-labs/WTLWifiGuard).

## Licence

ISC, see [LICENSE](LICENSE).
