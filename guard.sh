#!/bin/bash
# <wtl> project: gpu-guard | file: guard.sh | author: watchthelight </wtl>
# Boot-time GPU driver guard (LaunchDaemon org.watchthelight.gpu-guard, root). stage.sh records a staged driver boot in
# pending.json before the reboot. On that boot this script waits for the login, then gives the user a window (default
# 180 s) to confirm that the screen works: the Good button of the dialog it shows, or `gpu-guard-ok` (which a helper,
# a second machine over ssh or an agent runs when the user says Good). No confirmation in time, or the driver kexts not
# loaded at all, means the panel is probably frozen: the guard captures the driver's counters and log, installs the
# recovery package (the last known good driver) and restarts. One automatic restart at most; a rollback boot is checked
# and recorded, never rolled back again. Only the person looking at the screen confirms: a screenshot can look fine
# while the panel is frozen.
#   GPU_GUARD_DRY=1 guard.sh       no install, no reboot (the dry run); it writes nothing outside the log: the attempt
#                                  file is a temporary copy (or GPU_GUARD_PENDING=<file>), the dialog's answer and the
#                                  captures go to a temporary folder
# Settings: /Library/Application Support/gpu-guard/gpu-guard.conf (GPU_GUARD_CONF=<file> for another one), see
# gpu-guard.conf.example. The guard runs as root and trusts only what root owns: it ignores a config, and refuses a
# recovery package, that a normal user can write to (or that sits in a folder a normal user can write to).
set -u
ROOTDIR=${GUARD_ROOT:-}
# --- trust checks ---
TRUST_UID=${GUARD_TRUST_UID:-0}
# own_ok PATH: not a link, owned by root, not writable by group or others
own_ok() {
  local s
  [ ! -L "$1" ] && [ -e "$1" ] || return 1
  s=$(ls -ldn -- "$1" 2>/dev/null | awk '{print substr($1,1,10), $3}')
  [ "${s##* }" = "$TRUST_UID" ] || return 1
  case ${s%% *} in ?????w*|????????w*) return 1 ;; esac
  return 0
}
# trusted PATH: PATH and every folder above it (down to GUARD_ROOT) pass own_ok. A root daemon runs or reads only such files.
trusted() {
  local p=$1
  case $p in /*) ;; *) return 1 ;; esac
  while [ -n "$p" ] && [ "$p" != / ] && [ "$p" != "$ROOTDIR" ]; do
    own_ok "$p" || return 1
    p=${p%/*}
  done
  return 0
}
# tree_ok DIR: DIR and every folder above it are trusted, and nothing inside it is a link, owned by anyone but root, or
# writable by group or others. A root daemon that runs a package's install.sh also runs whatever that script uses.
tree_ok() {
  local bad
  trusted "$1" || return 1
  [ -d "$1" ] || return 0
  # find is the guard's time-limited wrapper there; a find that fails or is killed means the tree is not trusted
  bad=$(find "$1" \( -type l -o ! -user "$TRUST_UID" -o -perm -020 -o -perm -002 \) -print 2>&1) || return 1
  [ -z "$bad" ]
}
# parent_ok PATH: the folder PATH sits in cannot be used to rename or replace it: not a link, owned by root, and either
# sticky (like /Users/Shared) or not writable by group or others
parent_ok() {
  local d s
  d=$1; while [ "${d%/}" != "$d" ] && [ -n "${d%/}" ]; do d=${d%/}; done
  d=${d%/*}; [ -n "$d" ] || d=/
  [ ! -L "$d" ] && [ -d "$d" ] || return 1
  s=$(ls -ldn -- "$d" 2>/dev/null | awk '{print substr($1,1,10), $3}')
  [ "${s##* }" = "$TRUST_UID" ] || return 1
  case ${s%% *} in ?????????[tT]) return 0 ;; esac
  case ${s%% *} in ?????w*|????????w*) return 1 ;; esac
  return 0
}
# one_name FILE: a plain file with a single name (a second name is a hard link: a write or a chmod would reach the other file)
one_name() { [ -f "$1" ] && [ ! -L "$1" ] && [ "$(ls -ldn -- "$1" 2>/dev/null | awk '{print $2}')" = 1 ]; }
# recovery_ok DIR ROOT: DIR is a folder under ROOT, with no . or .. in its path
recovery_ok() {
  case $1 in */..|*/../*|*/.|*/./*) return 1 ;; esac
  case $1 in "$2"/?*) return 0 ;; esac
  return 1
}
# --- end trust checks ---
APP=$ROOTDIR/Library/Application\ Support/gpu-guard
CONF=${GPU_GUARD_CONF:-}
[ -n "$CONF" ] || { CONF=$APP/gpu-guard.conf; [ -e "$CONF" ] || CONF=$ROOTDIR/usr/local/etc/gpu-guard.conf; }   # the second is where 0.1.x put it
if [ -e "$CONF" ]; then
  if trusted "$CONF"; then . "$CONF"; else echo "gpu-guard: ignoring $CONF: it, or a folder above it, is not owned by root or can be written by others" >&2; fi
fi
USER_NAME=${GUARD_USER:-}
[ -n "$USER_NAME" ] || { echo "gpu-guard: GUARD_USER is not set in a root-owned $APP/gpu-guard.conf" >&2; exit 1; }
USER_HOME=$(dscl . -read "/Users/$USER_NAME" NFSHomeDirectory 2>/dev/null | awk '{print $2}'); [ -n "$USER_HOME" ] || USER_HOME=/Users/$USER_NAME
USER_UID=$(id -u "$USER_NAME" 2>/dev/null)
S=${GPU_GUARD_STATE:-${GUARD_STATE_DIR:-$USER_HOME/.cache/gpu-guard}}
P=${GPU_GUARD_PENDING:-$S/pending.json}
LOGDIR=${GUARD_LOG_DIR:-/Users/Shared/gpu-guard}
RECOVERY_ROOT=${GUARD_RECOVERY_ROOT:-$ROOTDIR/Library/Application Support/gpu-guard/recovery}   # a recovery package must be under it
DRY=${GPU_GUARD_DRY:-0}
# what the driver looks like; the defaults are NullMoth's NVIDIA driver (NVMTLDriver plugin, NVRM/NVRMFB/NVAccel kexts)
PLUGIN_REL=${GUARD_PLUGIN:-Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver}
KEXT_LOADED=${GUARD_KEXT:-nullmoth.NVRMFB}
BINARIES=${GUARD_BINARIES:-/$PLUGIN_REL /Library/Extensions/NVRM.kext/Contents/MacOS/NVRM /Library/Extensions/NVRMFB.kext/Contents/MacOS/NVRMFB /Library/Extensions/NVAccel.kext/Contents/MacOS/NVAccel}
KEXT_GREP=${GUARD_KEXT_GREP:-nullmoth|watchthelight}
SYSCTL_GREP=${GUARD_SYSCTL_GREP:-nvrmfb|nvaccel|nvgfx}
DMESG_GREP=${GUARD_DMESG_GREP:-nvrm|nvaccel|cursor|nullmoth}
IOREG_CLASS=${GUARD_IOREG_CLASS:-NVRMNVDAFramebuffer}
IOREG_KEYS=${GUARD_IOREG_KEYS:-NVRMTrace|NVRMTraceCount|nvrm-flip|driver-version|nullmoth-nv-ok}
CMDT=${GUARD_CMD_TIMEOUT:-20}              # seconds any one diagnostic command may take
CAPBUDGET=${GUARD_CAPTURE_BUDGET:-90}      # seconds for a whole capture; what is left over is skipped and noted
PATH=${GUARD_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}
# /usr/local/bin counts only when root owns it (with Homebrew on an Intel Mac it belongs to the user)
if [ -z "${GUARD_PATH:-}" ] && trusted "$ROOTDIR/usr/local/bin"; then PATH=$PATH:/usr/local/bin; fi
export PATH
PY=${GUARD_PYTHON:-/usr/bin/python3}
TD=$(mktemp -d "${TMPDIR:-/tmp}/gpu-guard.XXXXXX") || exit 1
trap 'rm -rf "$TD"' EXIT

# run_t SECS cmd args...: run under a time limit (macOS has no timeout command); 124 when it was killed
run_t() {
  local t=$1 p n=0; shift
  "$@" </dev/null & p=$!
  while kill -0 "$p" 2>/dev/null; do
    [ "$n" -lt $((t * 5)) ] || { kill -9 "$p" 2>/dev/null; return 124; }
    sleep 0.2; n=$((n + 1))
  done
  wait "$p"
}
# tcap SECS cmd args...: run_t with stdout and stderr taken from files, so a command that hangs cannot keep a pipe open
tcap() {
  local t=$1 o e rc; shift
  o=$(mktemp "$TD/o.XXXXXX") && e=$(mktemp "$TD/e.XXXXXX") || return 125
  run_t "$t" "$@" >"$o" 2>"$e"; rc=$?
  cat "$o"; cat "$e" >&2; rm -f "$o" "$e"; return $rc
}
# the commands that talk to the driver, the registry or the disk, each under the time limit
kextstat() { tcap "$CMDT" command kextstat "$@"; }
ioreg() { tcap "$CMDT" command ioreg "$@"; }
dmesg() { tcap "$CMDT" command dmesg "$@"; }
sysctl() { tcap "$CMDT" command sysctl "$@"; }
shasum() { tcap "$CMDT" command shasum "$@"; }
find() { tcap "$CMDT" command find "$@"; }

# the guard's own log, only in a folder that root owns (a user-made link there would make root write somewhere else)
LOGF=""
if { [ -d "$LOGDIR" ] || mkdir -p "$LOGDIR" 2>/dev/null; } && own_ok "$LOGDIR" && parent_ok "$LOGDIR" && [ ! -L "$LOGDIR/gpu-guard.log" ] \
   && { [ ! -e "$LOGDIR/gpu-guard.log" ] || one_name "$LOGDIR/gpu-guard.log"; }; then
  LOGF=$LOGDIR/gpu-guard.log; [ -e "$LOGF" ] || : > "$LOGF"; chmod 644 "$LOGF" 2>/dev/null
fi
log() { local m; m="$(date '+%F %T') $*"; echo "$m"; [ -z "$LOGF" ] || echo "$m" >> "$LOGF"; return 0; }
[ -n "$LOGF" ] || echo "gpu-guard: $LOGDIR is missing, not owned by root, in a folder others can change, or its log is a link or has a second name; not writing a log file" >&2

# the state folder is the user's (stage.sh writes pending.json there). Root reads from it, and writes only through
# put_file/setfield below, which replace a file and never follow a link; the folder itself must be the user's own.
state_ok() {
  local s
  [ -d "$S" ] && [ ! -L "$S" ] || return 1
  s=$(ls -ldn -- "$S" 2>/dev/null | awk '{print substr($1,1,10), $3}')
  [ "${s##* }" = "$USER_UID" ] || [ "${s##* }" = "$TRUST_UID" ] || return 1
  case ${s%% *} in ?????w*|????????w*) return 1 ;; esac
}
pending_ok() {
  local s
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  s=$(ls -ldn -- "$1" 2>/dev/null | awk '{print substr($1,1,10), $3}')
  [ "${s##* }" = "$USER_UID" ] || [ "${s##* }" = "$TRUST_UID" ] || return 1
  case ${s%% *} in ?????w*|????????w*) return 1 ;; esac
}
# put_file PATH TEXT: write beside it and rename over it. The new file is made with O_EXCL (set -C), so a link planted
# under its name is never followed, and with the mode from the umask. It is never chowned or chmoded by name (a hard link
# swapped in under the name would take the change): a file of root's in the user's folder is enough, because the user can
# delete it.
put_file() {
  local t n=0
  until t=$(dirname "$1")/.gg.$$.$RANDOM$RANDOM; ( umask 022; set -C; printf '%s\n' "$2" > "$t" ) 2>/dev/null; do
    n=$((n + 1)); [ "$n" -lt 20 ] || return 1
  done
  mv -f "$t" "$1" || { rm -f "$t"; return 1; }
}
# as_user CMD...: run as the user (plain when the guard does not run as root)
as_user() { if [ "$(id -u)" = 0 ]; then sudo -u "$USER_NAME" "$@"; else "$@"; fi; }
# ok_text FILE: what a confirmation file says (200 bytes at most), only when it is a plain file of the user or root with
# one name; a link or a hard link to some other file is not read
ok_text() {
  local s
  pending_ok "$1" || return 1
  s=$(ls -ldn -- "$1" 2>/dev/null | awk '{print $2}'); [ "$s" = 1 ] || return 1
  head -c 200 "$1" 2>/dev/null
}

if [ ! -f "$P" ]; then
  log "no pending attempt"; exit 0
fi
if [ ! -d "$S" ] && [ "$DRY" != 1 ]; then
  # as the user, so that a missing ~/.cache is not left behind owned by root
  as_user mkdir -p "$S" 2>/dev/null
fi
{ [ "$DRY" = 1 ] && [ ! -d "$S" ]; } || state_ok || { log "REFUSED: state folder $S is not a plain folder of $USER_NAME (a link, someone else's, or writable by others)"; exit 1; }
pending_ok "$P" || { log "REFUSED: $P is not a plain file of $USER_NAME or root, or is writable by others"; exit 1; }
# a dry run must never write started_boot or a result into the real pending file (a later staged boot would then be
# taken for an earlier one and go unguarded), nor a confirmation or a capture into the real state folder
W=$S; OKU=$S/ok-user
if [ "$DRY" = 1 ]; then
  W=$TD/work; mkdir "$W"
  if [ -z "${GPU_GUARD_PENDING:-}" ]; then T=$TD/pending.json; cp "$P" "$T"; P=$T; log "DRY: working on a copy ($P), the answer and the captures go to $W"; fi
fi
OK=$W/ok; RB=$W/rollback-now
BOOT=$(sysctl -n kern.boottime | sed -E 's/^\{ sec = ([0-9]+),.*/\1/')
case $BOOT in ''|*[!0-9]*) log "REFUSED: cannot read the boot time (sysctl kern.boottime); no decision is made without it"; exit 1 ;; esac
# kern.boottime is the wall clock minus the uptime, so it moves whenever the clock is corrected: by a second when network
# time arrives, by hours on a PC whose clock Windows keeps in local time. kern.bootsessionuuid is made once per boot and
# stays. Both are recorded; the id decides when both sides have one, else the times have to agree within 10 seconds.
SESSION=$(sysctl -n kern.bootsessionuuid 2>/dev/null)
is_id() { case ${1:-} in *[!0-9A-Fa-f-]*) return 1 ;; ????????-????-????-????-????????????) return 0 ;; *) return 1 ;; esac; }
is_id "$SESSION" || SESSION=""
# same_boot TIME ID: was this recorded in the boot that runs now?
same_boot() {
  if [ -n "$SESSION" ] && is_id "${2:-}"; then [ "$2" = "$SESSION" ]; return; fi
  case ${1:-} in ''|*[!0-9]*) return 1 ;; esac
  [ "$(( $1 > BOOT ? $1 - BOOT : BOOT - $1 ))" -le 10 ]
}
field() { $PY -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2], ""); print(v if not isinstance(v,bool) else int(v))' "$P" "$1"; }
# setfield KEY JSON: the file is rewritten as a new file and renamed over the old one (same owner), so a link is replaced, not followed
setfield() { $PY - "$P" "$1" "$2" <<'PYEOF'
import json, os, sys, tempfile
p, k, v = sys.argv[1:4]
d = json.load(open(p))
try: v = json.loads(v)
except Exception: pass
d[k] = v
st = os.lstat(p)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(os.path.abspath(p)), prefix=".gg.")
# on the open descriptor, never by name: the folder is the user's, who could swap the name for a link between the steps
try: os.fchown(fd, st.st_uid, st.st_gid)
except OSError: pass
os.fchmod(fd, 0o644)
with os.fdopen(fd, "w") as f: json.dump(d, f, indent=1)
os.replace(tmp, p)
PYEOF
}
ATTEMPT=$(field attempt); LABEL=$(field label); RECOVERY=$(field recovery)
case $ATTEMPT in ''|.*|*[!A-Za-z0-9._-]*) log "REFUSED: the attempt id in $P is empty or has characters other than letters, digits, . _ -"; exit 1 ;; esac
TIMEOUT=$(field timeout); case $TIMEOUT in ''|*[!0-9]*) TIMEOUT=180 ;; esac
REBOOTS=$(field auto_reboots); case $REBOOTS in ''|*[!0-9]*) REBOOTS=0 ;; esac
STARTED=$(field started_boot); RESULT=$(field result); STAGED_BOOT=$(field staged_boot)
STARTED_ID=$(field started_session); STAGED_ID=$(field staged_session)

# give_back: the capture is written in a folder only root can reach (CAP) and handed over at the end by a copy that runs as
# the user, into the folder the user made for it (CAPDEST). Root never writes, copies or chowns by name in the user's folder,
# so nothing there (a renamed folder, a link, a hard link) can redirect it.
give_back() {
  [ -n "${CAP:-}" ] && [ -n "${CAPDEST:-}" ] && [ "$CAP" != "$CAPDEST" ] || return 0
  ( cd "$CAP" && tar -cf - . ) | as_user tar -xf - -C "$CAPDEST" 2>/dev/null
  return 0
}
# capture TAG: a work folder of its own in $TD and a new folder for the user (an existing name, or a link planted there, is
# never reused); sets CAP and CAPDEST. Each command has its time limit, and when the whole capture has used its budget the
# rest is skipped and noted in skipped.txt.
capture() {
  local d=$W/$ATTEMPT-$1 n=0 c until
  until=$(( $(date +%s) + CAPBUDGET ))
  CAP=""; CAPDEST=""
  if [ "$DRY" = 1 ]; then
    while ! mkdir "$d" 2>/dev/null; do n=$((n + 1)); [ "$n" -le 50 ] || { log "capture $1: no free folder name"; return 1; }; d=$W/$ATTEMPT-$1.$n; done
    CAP=$d; CAPDEST=$d
  else
    while ! as_user mkdir "$d" 2>/dev/null; do n=$((n + 1)); [ "$n" -le 50 ] || { log "capture $1: no free folder name"; return 1; }; d=$W/$ATTEMPT-$1.$n; done
    CAPDEST=$d; CAP=$(mktemp -d "$TD/cap.XXXXXX") || { CAP=""; return 1; }
  fi
  d=$CAP
  for c in kextstat sums sysctl props dmesg ioreg windowserver crashes screen; do
    [ "$(date +%s)" -lt "$until" ] || { echo "skipped $c: the capture budget of ${CAPBUDGET}s is used" >> "$d/skipped.txt"; continue; }
    case $c in
      kextstat) kextstat 2>/dev/null | grep -E "$KEXT_GREP" > "$d/kextstat.txt" ;;
      # shellcheck disable=SC2086  # GUARD_BINARIES is a space-separated list
      sums) shasum -a 256 $BINARIES 2>/dev/null | cut -c1-12,65- > "$d/driver-sums.txt" ;;
      sysctl) sysctl debug 2>/dev/null | grep -iE "$SYSCTL_GREP" > "$d/sysctl.txt" ;;
      props) [ -z "$HOLD_PROP" ] || ioreg -rn "$HOLD_SERVICE" -l -w0 2>/dev/null | grep -oE '"[a-z-]+" = "[^"]*"' > "$d/driver-props.txt" ;;
      dmesg) dmesg 2>/dev/null | grep -iE "$DMESG_GREP" | tail -400 > "$d/dmesg-driver.txt" ;;
      ioreg) ioreg -r -c "$IOREG_CLASS" -l -w0 2>/dev/null | grep -E "\"($IOREG_KEYS)\"" | cut -c1-4000 > "$d/ioreg-fb.txt" ;;
      windowserver) pgrep -x WindowServer >/dev/null && echo "WindowServer running (pid $(pgrep -x WindowServer | head -1))" > "$d/windowserver.txt" || echo "WindowServer NOT running" > "$d/windowserver.txt" ;;
      crashes) find /Library/Logs/DiagnosticReports "$USER_HOME/Library/Logs/DiagnosticReports" \( -name '*.ips' -o -name '*.panic' \) -newermt "@$BOOT" 2>/dev/null > "$d/crashes.txt" ;;
      # a screen capture through the compositor: on one test boot it was fine while the panel was frozen, so a good
      # capture here with no confirmation points at the flip path, a bad one at the driver as a whole
      # (it runs as the user, so it writes into the user's own folder: $d is a folder only root can reach)
      screen) run_t "$CMDT" launchctl asuser "$USER_UID" sudo -u "$USER_NAME" screencapture -x "$CAPDEST/screen.png" 2>/dev/null ;;
    esac
  done
  log "captured $1 -> $CAPDEST"
}
kexts_loaded() { kextstat 2>/dev/null | grep -q "$KEXT_LOADED"; }
# display_armed: the driver's own verdict on whether the display came up, read from an IORegistry property of its
# service (HOLD_SERVICE, HOLD_PROP, HOLD_ARMED in the config; for NullMoth, NVRM's nvrm-boot-hold = "display armed").
# Loaded kexts are not enough: a driver whose boot hold timed out mid bring-up leaves the desktop on software
# rendering with every kext in place. An empty HOLD_PROP turns the check off.
HOLD_SERVICE=${HOLD_SERVICE:-NVRM}; HOLD_PROP=${HOLD_PROP:-nvrm-boot-hold}; HOLD_ARMED=${HOLD_ARMED:-display armed}
hold_state() { [ -n "$HOLD_PROP" ] || { echo "$HOLD_ARMED"; return; }; ioreg -rn "$HOLD_SERVICE" -l -w0 2>/dev/null | sed -nE "s/.*\"$HOLD_PROP\" = \"([^\"]*)\".*/\1/p" | head -1; }
display_armed() { [ "$(hold_state)" = "$HOLD_ARMED" ]; }
plugin_sum() { shasum -a 256 "/$PLUGIN_REL" 2>/dev/null | cut -c1-12; }
console_user() { stat -f %Su /dev/console 2>/dev/null; }
wait_login() {
  # the window starts when the user is logged in and the compositor runs; a boot that never shows the login screen is
  # the driver installer's own fallback's job, so this waits without a cap
  while [ "$(console_user)" != "$USER_NAME" ] || ! pgrep -x WindowServer >/dev/null; do sleep 5; done
  sleep "${GUARD_LOGIN_SETTLE:-10}"
}
# the dialog in the user's session: its Good button is one of the two confirmations (gpu-guard-ok is the other). The
# text goes to osascript as arguments, never into the script, so a quote in a label cannot break or change it.
ask_dialog() {
  local msg
  msg="Driver boot $ATTEMPT ($LABEL).

If you can read this and the screen updates, click Good (or run gpu-guard-ok) within $TIMEOUT seconds. Otherwise the last good driver is put back and the Mac restarts by itself."
  ANS=$TD/dialog-answer; : > "$ANS"
  launchctl asuser "$USER_UID" sudo -u "$USER_NAME" osascript \
    -e 'on run argv' \
    -e 'display dialog (item 1 of argv) buttons {"Roll back now", "Good"} default button "Good" with title (item 3 of argv) with icon caution giving up after (item 2 of argv as integer)' \
    -e 'end run' "$msg" "$TIMEOUT" "GPU guard $ATTEMPT" > "$ANS" 2>/dev/null &
  DIALOG_PID=$!
}
# dialog_check: act on the dialog's answer once it has one
dialog_check() {
  [ -n "${ANS:-}" ] && [ -s "$ANS" ] || return 0
  case "$(cat "$ANS")" in
    *"button returned:Good"*"gave up:false"*) put_file "$OK" "dialog $BOOT" ;;
    *"Roll back now"*) put_file "$RB" "rollback" ;;
  esac
  ANS=""
}
close_dialog() { kill "${DIALOG_PID:-0}" 2>/dev/null; pkill -P "${DIALOG_PID:-0}" 2>/dev/null; pkill -f " GPU guard $(echo "$ATTEMPT" | sed 's/\./\\./g')\$" 2>/dev/null; return 0; }
# said_good FILE: it holds a Good that was given in this boot, "good|dialog BOOTTIME [DATE TIME [BOOT ID]]"
said_good() {
  local t when
  t=$(ok_text "$1") || return 1
  when=${t#* }; same_boot "${when%% *}" "${t##* }"
}
confirmed() { said_good "$OK" || said_good "$OKU"; }
rollback() {
  local why=$1 want
  capture "rollback"
  if [ ! -f "$RECOVERY/install.sh" ]; then log "ROLLBACK IMPOSSIBLE: no $RECOVERY/install.sh"; setfield result '"stuck"'; setfield reason "\"no recovery package: $why\""; give_back; return 1; fi
  # root runs install.sh and what it uses, so the whole package and every folder above it must be root's (stage.sh says the same when staging)
  if ! recovery_ok "$RECOVERY" "$RECOVERY_ROOT"; then
    log "ROLLBACK REFUSED: $RECOVERY is not a folder under the recovery folder $RECOVERY_ROOT (GUARD_RECOVERY_ROOT in the config)"
    setfield result '"stuck"'; setfield reason "\"recovery package not under the recovery folder: $why\""; give_back; return 1
  fi
  if ! tree_ok "$RECOVERY"; then
    log "ROLLBACK REFUSED: $RECOVERY, a folder above it, or a file inside it is a link, is not owned by root or can be written by others"
    setfield result '"stuck"'; setfield reason "\"recovery package not owned by root: $why\""; give_back; return 1
  fi
  if [ "$DRY" = 1 ]; then log "DRY: would install $RECOVERY and restart ($why)"; setfield result '"rolled-back"'; setfield reason "\"$why\""; give_back; return 0; fi
  log "rollback ($why): installing $RECOVERY"
  # the rollback boot checks the plugin against this sum, so a failed install is not taken for a recovered driver
  want=$(shasum -a 256 "$RECOVERY/$PLUGIN_REL" 2>/dev/null | cut -c1-12)
  [ -n "$want" ] || log "the recovery package has no $PLUGIN_REL: the rollback boot cannot verify the driver"
  setfield recovery_expected "\"$want\""
  IL=${CAP:+$CAP/install.log}; IL=${IL:-$TD/install.log}
  ILSHOWN=${CAPDEST:+$CAPDEST/install.log}; ILSHOWN=${ILSHOWN:-$IL}
  if (cd "$RECOVERY" && run_t "${GUARD_INSTALL_TIMEOUT:-600}" bash ./install.sh) > "$IL" 2>&1; then
    log "recovery package installed (plugin now $(plugin_sum))"; setfield recovery_install '"ok"'
  else
    log "RECOVERY INSTALL FAILED (see $ILSHOWN); restarting anyway, the installer's own fallback may apply"
    setfield recovery_install '"failed"'
  fi
  give_back
  setfield result '"rolled-back"'; setfield reason "\"$why\""; setfield auto_reboots "$((REBOOTS + 1))"
  run_t "$CMDT" sync; sleep 2
  shutdown -r now "gpu-guard rollback $ATTEMPT: $why"
}

log "guard start: attempt=$ATTEMPT label='$LABEL' recovery=$RECOVERY timeout=${TIMEOUT}s boot=$BOOT started_boot=${STARTED:-none} result=${RESULT:-none} auto_reboots=$REBOOTS dry=$DRY"
case "$RESULT" in
  pass|stuck|pass-after-rollback|failed-after-rollback) log "attempt already finished ($RESULT); nothing to do"; exit 0 ;;
esac
if [ "$RESULT" = "rolled-back" ]; then
  log "this is the rollback boot; checking the recovery driver"
  wait_login
  want=$(field recovery_expected); have=$(plugin_sum)
  if [ -z "$want" ]; then
    setfield result '"failed-after-rollback"'; setfield reason "\"the recovery package had no $PLUGIN_REL, so the recovery plugin could not be verified (have $have; install $(field recovery_install))\""
    log "ROLLBACK BOOT CANNOT BE VERIFIED (the recovery package has no plugin to compare with): left for a person"; exit 1
  fi
  if [ "$have" != "$want" ]; then
    setfield result '"failed-after-rollback"'; setfield reason "\"recovery plugin not in place (have $have, want $want; install $(field recovery_install))\""
    log "ROLLBACK BOOT STILL ON THE STAGED PLUGIN ($have, want $want): left for a person"; exit 1
  fi
  if kexts_loaded && display_armed; then setfield result '"pass-after-rollback"'; setfield recovery_plugin "\"$have\""; log "rollback boot ok: kexts loaded, display armed, plugin $have"; exit 0; fi
  if kexts_loaded; then
    setfield result '"failed-after-rollback"'; setfield reason "\"recovery driver loaded but the display did not arm ($HOLD_PROP: $(hold_state))\""
    log "ROLLBACK BOOT WITHOUT AN ARMED DISPLAY ($HOLD_PROP: $(hold_state)): software rendering, left for a person"; exit 1
  fi
  setfield result '"failed-after-rollback"'; log "ROLLBACK BOOT WITHOUT THE DRIVER KEXTS: left for a person"; exit 1
fi
# staged in this very boot (install.sh bootstraps the daemon, which runs at load): the staged driver has not booted yet
if [ -z "$STARTED" ] && [ -n "$STAGED_BOOT" ] && same_boot "$STAGED_BOOT" "$STAGED_ID" && [ "$DRY" != 1 ]; then
  log "attempt $ATTEMPT was staged in this boot; waiting for the reboot"; exit 0
fi
# a started marker from an earlier boot with no result: that boot never got a decision (a panic the user power-cycled,
# or a restart before the window closed); the staged driver is not trusted
if [ -n "$STARTED" ] && ! same_boot "$STARTED" "$STARTED_ID"; then
  if [ "$REBOOTS" -ge 1 ]; then setfield result '"stuck"'; setfield reason '"second boot without a confirmation"'; log "STUCK: no further restart"; exit 1; fi
  wait_login; rollback "earlier boot $STARTED ended without a confirmation"; exit $?
fi
setfield started_session "\"$SESSION\""; setfield started_boot "$BOOT"; rm -f "$OK" "$RB"; [ "$DRY" = 1 ] || rm -f "$OKU"
wait_login
log "logged in; window of ${TIMEOUT}s for the user's confirmation starts now"
capture "login"; give_back
if ! kexts_loaded; then log "driver kexts not loaded"; rollback "$KEXT_LOADED not loaded after login"; exit $?; fi
# the desktop is up, so the bring-up is over one way or the other: an unarmed display now means software rendering,
# and no window is worth waiting for (nobody would confirm a desktop that is not accelerated)
if ! display_armed; then log "display not armed after login ($HOLD_PROP: $(hold_state))"; rollback "display not armed after login ($HOLD_PROP: $(hold_state))"; exit $?; fi
ask_dialog
deadline=$(( $(date +%s) + TIMEOUT ))
while [ "$(date +%s)" -lt "$deadline" ]; do
  dialog_check
  confirmed && break
  [ -f "$RB" ] && { log "rollback asked for in the dialog"; rollback "rolled back on request"; exit $?; }
  sleep "${GUARD_POLL:-2}"
done
dialog_check
if confirmed; then
  how=$(ok_text "$OK" || ok_text "$OKU"); ! is_id "${how##* }" || how=${how% *}   # the id is for the guard, not for the log
  setfield result '"pass"'; setfield reason "\"confirmed by the user ($how)\""; log "PASS $ATTEMPT: confirmed ($how)"
  close_dialog; exit 0
fi
log "NO CONFIRMATION for $ATTEMPT within ${TIMEOUT}s"
if [ "$REBOOTS" -ge 1 ]; then setfield result '"stuck"'; setfield reason '"no confirmation after a rollback"'; log "STUCK"; exit 1; fi
rollback "no confirmation within ${TIMEOUT}s of login"
