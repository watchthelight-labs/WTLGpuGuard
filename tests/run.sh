#!/bin/bash
# <wtl> project: gpu-guard | file: tests/run.sh | author: watchthelight </wtl>
# Host tests for guard.sh, stage.sh and install.sh. They run on Linux and on macOS, with stub commands in a PATH folder
# and a fake root folder (GUARD_ROOT), and change nothing outside a temporary folder. Needs bash and python3.
#   bash tests/run.sh
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
BASE=$(mktemp -d "${TMPDIR:-/tmp}/gpu-guard-test.XXXXXX")
trap '[ -n "${KEEP_TEST_TMP:-}" ] || rm -rf "$BASE"' EXIT
PYBIN=$(command -v python3 || command -v python)
FAILS=0; N=0
ok()   { N=$((N + 1)); echo "ok   $1"; }
fail() { N=$((N + 1)); FAILS=$((FAILS + 1)); echo "FAIL $1${2:+: $2}"; }
sha256() { sha256sum "$@" 2>/dev/null || shasum -a 256 "$@"; }   # macOS has no sha256sum
check() { local name=$1; shift; if "$@"; then ok "$name"; else fail "$name"; fi; }
has() { grep -q -- "$2" "$1" 2>/dev/null; }
nothas() { ! grep -q -- "$2" "$1" 2>/dev/null; }
json() { "$PYBIN" -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2], ""); print(v)' "$1" "$2"; }

# new_env: a fresh fake machine in $T: root folder $R, user "$U" with home $T/home, stubs in $T/bin
new_env() {
  T=$(mktemp -d "$BASE/t.XXXXXX"); R=$T/root; U=$(id -un); UIDN=$(id -u)
  mkdir -p "$R/Library/Application Support/gpu-guard" "$R/Library/LaunchDaemons" "$R/usr/local/bin" "$R/usr/local/etc" "$T/bin" "$T/tmp" "$T/home/.cache/gpu-guard" "$R/log" "$R/Users/Shared"
  chmod 755 "$R" "$R/Library/Application Support/gpu-guard" "$R/log"
  S=$T/home/.cache/gpu-guard; CALLS=$T/calls.log; : > "$CALLS"
  printf 'GUARD_USER=%s\nGUARD_RECOVERY_ROOT=%s\n' "$U" "$R/recovery" > "$R/conf"; chmod 644 "$R/conf"
  make_stubs
  # a recovery package, with the plugin at the default path
  REC=$R/recovery/good; mkdir -p "$REC/Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS"
  printf 'recovery plugin\n' > "$REC/Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver"
  printf '#!/bin/bash\necho installed >> "%s/install-ran"\n' "$T" > "$REC/install.sh"; chmod 755 "$REC/install.sh"
  chmod 755 "$R/recovery" "$REC"
  : > "$T/kexts"; echo "nullmoth.NVRMFB loaded" > "$T/kexts"; echo '"nvrm-boot-hold" = "display armed"' > "$T/ioreg"
  export GUARD_ROOT=$R GUARD_TRUST_UID=$UIDN GPU_GUARD_CONF=$R/conf GUARD_STATE_DIR=$S GUARD_LOG_DIR=$R/log
  export GUARD_PATH="$T/bin:/usr/bin:/bin" GUARD_PYTHON=$PYBIN TMPDIR=$T/tmp GUARD_LOGIN_SETTLE=0 GUARD_POLL=0.2 GUARD_CMD_TIMEOUT=2
  export STUB_CALLS=$CALLS STUB_T=$T STUB_USER=$U STUB_HOME=$T/home
  unset GPU_GUARD_DRY GPU_GUARD_PENDING GPU_GUARD_STATE STUB_ROOT_ID STUB_DIALOG STUB_IOREG_SLEEP STUB_SWAP STUB_PLANT STUB_PLANTU STUB_HARDU STUB_OKU STUB_SESSION
}
make_stubs() {
  local b=$T/bin
  w() { cat > "$b/$1"; chmod 755 "$b/$1"; }
  w sysctl <<'X'
#!/bin/bash
case "$*" in *kern.boottime*) echo "{ sec = ${STUB_BOOT:-1000}, usec = 5 } Thu Jan  1 00:16:40 1970" ;; *bootsessionuuid*) [ -n "${STUB_SESSION:-}" ] || exit 1; echo "$STUB_SESSION" ;; debug*) echo "debug.nvrmfb = 1" ;; esac
X
  w dscl <<'X'
#!/bin/bash
echo "NFSHomeDirectory: $STUB_HOME"
X
  w id <<'X'
#!/bin/bash
if [ "$1" = -u ] && [ -z "${2:-}" ] && [ -n "${STUB_ROOT_ID:-}" ]; then echo 0; else exec /usr/bin/id "$@"; fi
X
  w kextstat <<'X'
#!/bin/bash
cat "$STUB_T/kexts"
X
  w ioreg <<'X'
#!/bin/bash
[ -z "${STUB_IOREG_SLEEP:-}" ] || sleep "$STUB_IOREG_SLEEP"
cat "$STUB_T/ioreg"
X
  w dmesg <<'X'
#!/bin/bash
echo "nvrm: fake line"
X
  w shasum <<'X'
#!/bin/bash
shift 2; sha256sum "$@" 2>/dev/null || /usr/bin/shasum -a 256 "$@"
X
  w stat <<'X'
#!/bin/bash
if [ "$1" = -f ] && [ "$2" = %Su ]; then echo "$STUB_USER"; else exec /usr/bin/stat "$@"; fi
X
  w pgrep <<'X'
#!/bin/bash
echo 4242
X
  w pkill <<'X'
#!/bin/bash
echo "pkill $*" >> "$STUB_CALLS"
X
  w sync <<'X'
#!/bin/bash
exit 0
X
  w shutdown <<'X'
#!/bin/bash
echo "shutdown $*" >> "$STUB_CALLS"
X
  w screencapture <<'X'
#!/bin/bash
for a; do :; done; echo png > "$a"
X
  w launchctl <<'X'
#!/bin/bash
echo "launchctl $*" >> "$STUB_CALLS"
if [ "$1" = asuser ]; then shift 2; exec "$@"; fi
X
  w sudo <<'X'
#!/bin/bash
echo "sudo $*" >> "$STUB_CALLS"
while [ "${1:-}" = -S ] || [ "${1:-}" = -n ] || [ "${1:-}" = -v ]; do shift; done
[ "${1:-}" = -p ] && shift 2
[ "${1:-}" = -u ] && shift 2
[ $# -gt 0 ] || exit 0
exec "$@"
X
  # with STUB_SWAP=<file>, a call on one of the guard's temporary files first swaps the name for a link to that file, as a
  # user who watches the folder could; a chown or chmod that follows the link is recorded (chmod really changes the mode)
  w chown <<'X'
#!/bin/bash
echo "chown $*" >> "$STUB_CALLS"
last=${!#}
case $(basename "$last") in .gg.*) [ -z "${STUB_SWAP:-}" ] || { [ -L "$last" ] || { rm -f "$last"; ln -s "$STUB_SWAP" "$last"; }; } ;; esac
case " $* " in *" -h "*) ;; *) [ ! -L "$last" ] || echo "chown followed $last" >> "$STUB_T/followed" ;; esac
X
  w chmod <<'X'
#!/bin/bash
last=${!#}
case $(basename "$last") in .gg.*) [ -z "${STUB_SWAP:-}" ] || { [ -L "$last" ] || { rm -f "$last"; ln -s "$STUB_SWAP" "$last"; }; } ;; esac
exec /bin/chmod "$@"
X
  w osascript <<'X'
#!/bin/bash
{ echo "osascript"; for a; do printf 'ARG<<%s>>\n' "$a"; done; } >> "$STUB_T/osa.log"
[ -z "${STUB_PLANT:-}" ] || ln -sf "$STUB_PLANT" "$STUB_STATE/ok"
[ -z "${STUB_PLANTU:-}" ] || ln -sf "$STUB_PLANTU" "$STUB_STATE/ok-user"
[ -z "${STUB_HARDU:-}" ] || ln -f "$STUB_HARDU" "$STUB_STATE/ok-user"
[ -z "${STUB_OKU:-}" ] || echo "$STUB_OKU" > "$STUB_STATE/ok-user"
[ -z "${STUB_DIALOG:-}" ] || echo "$STUB_DIALOG"
X
}
# stage_pending ATTEMPT [extra json fields]: a pending.json as stage.sh writes it
stage_pending() {
  "$PYBIN" - "$S/pending.json" "$1" "$REC" "${2:-}" <<'PY'
import json, sys
d = {"attempt": sys.argv[2], "label": "test build", "recovery": sys.argv[3], "timeout": 3, "auto_reboots": 0, "staged_boot": 1}
d.update(json.loads(sys.argv[4] or "{}"))
json.dump(d, open(sys.argv[1], "w"), indent=1)
PY
}
run_guard() { bash "$HERE/guard.sh" > "$T/out.txt" 2>&1; RC=$?; }
export STUB_STATE_UNUSED=1

echo "== idle boot"
new_env; rm -r "$T/home/.cache"
run_guard
check "no pending: exit 0" [ "$RC" = 0 ]
check "no pending: says so" has "$T/out.txt" "no pending attempt"
check "no pending: the state folder is not created" [ ! -e "$T/home/.cache" ]
check "no pending: the temporary folder is gone" [ -z "$(ls -A "$T/tmp")" ]

echo "== state folder created as the user, not as root"
new_env; rm -r "$T/home/.cache"; export STUB_ROOT_ID=1
PEND=$T/elsewhere.json; "$PYBIN" -c 'import json,sys; json.dump({"attempt":"t1","result":"pass"}, open(sys.argv[1],"w"))' "$PEND"
GPU_GUARD_PENDING=$PEND run_guard
check "the folder is made through sudo -u <user>" has "$CALLS" "sudo -u $U mkdir -p $S"
check "the folder exists" [ -d "$S" ]
unset STUB_ROOT_ID

echo "== a good boot: the user says Good"
new_env; stage_pending good-1; export STUB_DIALOG="button returned:Good, gave up:false" STUB_STATE=$S
run_guard
check "pass: exit 0" [ "$RC" = 0 ]
check "pass: result" [ "$(json "$S/pending.json" result)" = pass ]
check "pass: the recovery was not installed" [ ! -e "$T/install-ran" ]
check "pass: no restart" nothas "$CALLS" shutdown
check "pass: ok holds this boot" has "$S/ok" "dialog 1000"
check "pass: login capture made" [ -f "$S/good-1-login/kextstat.txt" ]
check "pass: the dialog closed" has "$CALLS" pkill

echo "== the dialog text goes in as arguments, not as script"
new_env; stage_pending q-1 '{"label": "a\"b\\c do shell script \"x\""}'; export STUB_DIALOG="button returned:Good, gave up:false" STUB_STATE=$S
run_guard
check "label with quotes: the script text has none of it" nothas "$T/osa.log" 'ARG<<display dialog.*do shell script'
check "label with quotes: it arrives as an argument" has "$T/osa.log" 'do shell script'
check "label with quotes: the guard still passes" [ "$(json "$S/pending.json" result)" = pass ]

echo "== no confirmation: rollback with a root-owned recovery package"
new_env; stage_pending fail-1 '{"timeout": 2}'; export STUB_STATE=$S
run_guard
check "rollback: restarted" has "$CALLS" "shutdown -r now"
check "rollback: install.sh ran" [ -f "$T/install-ran" ]
check "rollback: result" [ "$(json "$S/pending.json" result)" = rolled-back ]
check "rollback: expected sum recorded" [ -n "$(json "$S/pending.json" recovery_expected)" ]
check "rollback: install.log kept" [ -f "$S/fail-1-rollback/install.log" ]
check "rollback: one restart counted" [ "$(json "$S/pending.json" auto_reboots)" = 1 ]

echo "== a recovery package a user can write is refused"
new_env; mkdir -p "$R/recovery/loose"; cp -r "$REC/." "$R/recovery/loose/"; chmod 775 "$R/recovery/loose"
stage_pending loose-1 "{\"timeout\": 2, \"recovery\": \"$R/recovery/loose\"}"
run_guard
check "group-writable package: install.sh not run" [ ! -e "$T/install-ran" ]
check "group-writable package: no restart" nothas "$CALLS" shutdown
check "group-writable package: stuck" [ "$(json "$S/pending.json" result)" = stuck ]
new_env; mkdir -p "$R/real"; cp -r "$REC" "$R/real/pkg"; ln -s "$R/real" "$R/link"
stage_pending link-1 "{\"timeout\": 2, \"recovery\": \"$R/link/pkg\"}"
run_guard
check "package behind a symbolic link: refused" [ "$(json "$S/pending.json" result)" = stuck ]
check "package behind a symbolic link: install.sh not run" [ ! -e "$T/install-ran" ]

echo "== a world-writable file or a link inside the recovery package is refused too"
new_env; mkdir -p "$REC/lib"; printf 'echo hi\n' > "$REC/lib/helper.sh"; chmod 777 "$REC/lib/helper.sh"
printf '#!/bin/bash\n. "$(dirname "$0")/lib/helper.sh"\necho installed >> "%s/install-ran"\n' "$T" > "$REC/install.sh"
stage_pending nest-1 '{"timeout": 2}'; run_guard
check "writable helper inside the package: install.sh not run" [ ! -e "$T/install-ran" ]
check "writable helper inside the package: no restart" nothas "$CALLS" shutdown
check "writable helper inside the package: stuck" [ "$(json "$S/pending.json" result)" = stuck ]
new_env; mkdir -p "$REC/lib"; printf 'echo hi\n' > "$REC/lib/helper.sh"; chmod 644 "$REC/lib/helper.sh"; ln -s /etc/hostname "$REC/lib/link"
stage_pending nest-2 '{"timeout": 2}'; run_guard
check "link inside the package: install.sh not run" [ ! -e "$T/install-ran" ]
new_env; mkdir -p "$REC/lib/deep"; printf 'echo hi\n' > "$REC/lib/deep/helper.sh"; chmod 644 "$REC/lib/deep/helper.sh"; chmod 755 "$REC/lib" "$REC/lib/deep"
printf '#!/bin/bash\n. "$(dirname "$0")/lib/deep/helper.sh"\necho installed >> "%s/install-ran"\n' "$T" > "$REC/install.sh"
stage_pending nest-3 '{"timeout": 2}'; run_guard
check "clean tree with nested folders: install.sh runs" [ -f "$T/install-ran" ]
check "clean tree with nested folders: restart" has "$CALLS" "shutdown -r now"

echo "== a config a user can write is ignored"
new_env; printf 'GUARD_USER=%s\ntouch "%s/pwned"\n' "$U" "$T" > "$R/conf"; chmod 666 "$R/conf"
stage_pending cfg-1
run_guard
check "writable config: not sourced" [ ! -e "$T/pwned" ]
check "writable config: exit 1" [ "$RC" = 1 ]
check "writable config: says why" has "$T/out.txt" "ignoring"
new_env; mkdir -p "$R/etc"; chmod 777 "$R/etc"; printf 'GUARD_USER=%s\n' "$U" > "$R/etc/conf"; chmod 644 "$R/etc/conf"
GPU_GUARD_CONF=$R/etc/conf run_guard
check "config in a writable folder: ignored" has "$T/out.txt" "ignoring"
new_env; stage_pending ok-1 '{"result": "pass"}'; run_guard
check "root-owned config: used" has "$T/out.txt" "attempt already finished"

echo "== state folder and pending.json that are not plain are refused"
new_env; rm -r "$S"; mkdir "$T/elsewhere"; ln -s "$T/elsewhere" "$S"; : > "$T/elsewhere/pending.json"
GPU_GUARD_PENDING=$T/elsewhere/pending.json run_guard
check "state folder is a link: refused" has "$T/out.txt" "REFUSED"
new_env; stage_pending lnk-1; mv "$S/pending.json" "$T/real.json"; ln -s "$T/real.json" "$S/pending.json"; run_guard
check "pending.json is a link: refused" has "$T/out.txt" "REFUSED"
new_env; stage_pending w-1; chmod 666 "$S/pending.json"; run_guard
check "pending.json writable by others: refused" has "$T/out.txt" "REFUSED"
new_env; stage_pending "../x"; run_guard
check "attempt id with a slash: refused" has "$T/out.txt" "REFUSED"
check "attempt id with a slash: nothing made outside" [ ! -e "$T/home/.cache/x-login" ]

echo "== a link planted for the answer file is replaced, not followed"
new_env; stage_pending sym-1; : > "$T/victim"; export STUB_DIALOG="button returned:Good, gave up:false" STUB_STATE=$S STUB_PLANT=$T/victim
run_guard
check "planted link: the victim is untouched" [ ! -s "$T/victim" ]
check "planted link: ok is a plain file with the boot" bash -c '[ ! -L "$1" ] && grep -q "dialog 1000" "$1"' _ "$S/ok"
unset STUB_PLANT

echo "== a temporary file swapped for a link is not chowned or chmoded through the link"
new_env; stage_pending race-1; : > "$T/victim"; /bin/chmod 600 "$T/victim"
export STUB_ROOT_ID=1 STUB_SWAP=$T/victim STUB_DIALOG="button returned:Good, gave up:false" STUB_STATE=$S
run_guard
check "swapped temporary file: the other file keeps its mode" [ "$(stat -c %a "$T/victim" 2>/dev/null || /usr/bin/stat -f %Lp "$T/victim")" = 600 ]
check "swapped temporary file: no chown went through a link" [ ! -e "$T/followed" ]
check "swapped temporary file: nothing in the state folder is chowned by name" nothas "$CALLS" "^chown"
unset STUB_ROOT_ID STUB_SWAP

echo "== the capture folder is swapped after the guard made it"
# after the guard has made <attempt>-login, the user moves it away and puts a folder of their own there, with links to a
# file of theirs (a symbolic link and a hard link); the guard must not write through them
new_env; stage_pending poc-1; export STUB_ROOT_ID=1 STUB_DIALOG="button returned:Good, gave up:false" STUB_STATE=$S STUB_S=$S
echo ORIGINAL > "$T/victim"
cat > "$T/bin/kextstat" <<'X'
#!/bin/bash
d=$STUB_S/poc-1-login
if [ -d "$d" ] && [ ! -e "$STUB_T/swapped" ]; then
  mv "$d" "$d.orig"; mkdir "$d"; ln -s "$STUB_T/victim" "$d/dmesg-driver.txt"; ln "$STUB_T/victim" "$d/kextstat.txt"; ln -s "$STUB_T/victim" "$d/crashes.txt"; touch "$STUB_T/swapped"
fi
cat "$STUB_T/kexts"
X
chmod 755 "$T/bin/kextstat"
run_guard
check "capture swap: the swap happened" [ -e "$T/swapped" ]
check "capture swap: the file behind the links is untouched" [ "$(cat "$T/victim")" = ORIGINAL ]
check "capture swap: the folder was made by the user" has "$CALLS" "sudo -u $U mkdir $S/poc-1-login"
check "capture swap: the capture was handed over by a copy run as the user" has "$CALLS" "sudo -u $U tar"
check "capture swap: nothing in the state folder is chowned" nothas "$CALLS" "^chown"
check "capture swap: the guard still passed" [ "$(json "$S/pending.json" result)" = pass ]
unset STUB_ROOT_ID STUB_S

echo "== a confirmation file that is a link, or has other names, is not read"
new_env; stage_pending oku-1 '{"timeout": 3}'; echo "secret 1000 text" > "$T/victim"; export STUB_DIALOG="" STUB_STATE=$S STUB_PLANTU=$T/victim
run_guard
check "link as ok-user: its text is not read into the log" nothas "$T/out.txt" "secret"
check "link as ok-user: it is not a confirmation" has "$T/out.txt" "NO CONFIRMATION"
unset STUB_PLANTU
new_env; stage_pending oku-2 '{"timeout": 3}'; echo "secret 1000 text" > "$T/victim"; export STUB_DIALOG="" STUB_STATE=$S STUB_HARDU=$T/victim
run_guard
check "hard link as ok-user: its text is not read into the log" nothas "$T/out.txt" "secret"
check "hard link as ok-user: it is not a confirmation" has "$T/out.txt" "NO CONFIRMATION"
unset STUB_HARDU
new_env; stage_pending oku-3 '{"timeout": 3}'; export STUB_DIALOG="" STUB_STATE=$S STUB_OKU="good 1000 now"
run_guard
check "plain ok-user with this boot: it confirms" has "$T/out.txt" "PASS oku-3"
unset STUB_OKU

echo "== the result is written through the open file, not by name"
new_env; stage_pending race-2; : > "$T/victim"; chmod 600 "$T/victim"
cat > "$T/bin/pyrace" <<X
#!/bin/bash
# the same python, but a chown or chmod by name on a .gg. file first swaps the name for a link to the victim file
[ "\$1" = - ] || exec "$PYBIN" "\$@"
shift
exec "$PYBIN" -c '
import os, sys
def swap(path):
    if isinstance(path, str) and os.path.basename(path).startswith(".gg.") and not os.path.islink(path):
        os.remove(path); os.symlink(os.environ["STUB_SWAP"], path)
for n in ("chown", "chmod"):
    def mk(real):
        def f(path, *a, **k):
            swap(path); return real(path, *a, **k)
        return f
    setattr(os, n, mk(getattr(os, n)))
sys.argv = ["-"] + sys.argv[1:]
exec(sys.stdin.read())
' "\$@"
X
chmod 755 "$T/bin/pyrace"; export STUB_SWAP=$T/victim GUARD_PYTHON=$T/bin/pyrace STUB_DIALOG="button returned:Good, gave up:false" STUB_STATE=$S
run_guard
check "swapped temporary file: the other file keeps its mode" [ "$(stat -c %a "$T/victim" 2>/dev/null || /usr/bin/stat -f %Lp "$T/victim")" = 600 ]
check "swapped temporary file: the result was written" [ "$(json "$S/pending.json" result)" = pass ]
unset STUB_SWAP

echo "== dry run changes nothing"
new_env; stage_pending dry-1 '{"timeout": 2}'; echo "good 900 now" > "$S/ok-user"; echo "dialog 900" > "$S/ok"; echo rollback > "$S/rollback-now"
SUM=$(sha256 "$S/pending.json" | cut -c1-64); export STUB_STATE=$S
GPU_GUARD_DRY=1 run_guard
check "dry run: pending.json unchanged" [ "$(sha256 "$S/pending.json" | cut -c1-64)" = "$SUM" ]
check "dry run: the user's confirmations are still there" bash -c '[ -f "$1/ok" ] && [ -f "$1/ok-user" ] && [ -f "$1/rollback-now" ]' _ "$S"
check "dry run: no capture folder in the state folder" [ -z "$(ls -d "$S"/dry-1-* 2>/dev/null)" ]
check "dry run: no install, no restart" bash -c '[ ! -e "$1/install-ran" ] && ! grep -q shutdown "$2"' _ "$T" "$CALLS"
check "dry run: it says what it would do" has "$T/out.txt" "DRY: would install"
new_env; rm -r "$T/home/.cache"; export STUB_ROOT_ID=1
PEND=$T/elsewhere.json; "$PYBIN" -c 'import json,sys; json.dump({"attempt":"t1","result":"pass"}, open(sys.argv[1],"w"))' "$PEND"
GPU_GUARD_DRY=1 GPU_GUARD_PENDING=$PEND run_guard
check "dry run: a missing state folder is not made" [ ! -e "$T/home/.cache" ]
check "dry run: and no sudo call made it" nothas "$CALLS" "mkdir"
unset STUB_ROOT_ID

echo "== the dialog is closed by pid, not by a pattern that fits other attempts"
new_env; stage_pending test-1; export STUB_DIALOG="button returned:Good, gave up:false" STUB_STATE=$S; run_guard
check "pkill pattern is anchored at the end" has "$CALLS" 'pkill -f  GPU guard test-1\$'

echo "== a rollback package without the plugin cannot pass the rollback boot"
new_env; mkdir -p "$R/recovery/noplugin"; printf '#!/bin/bash\n' > "$R/recovery/noplugin/install.sh"; chmod 755 "$R/recovery/noplugin/install.sh"; chmod 755 "$R/recovery/noplugin"
stage_pending np-1 "{\"timeout\": 2, \"recovery\": \"$R/recovery/noplugin\"}"; export STUB_STATE=$S
run_guard
check "no plugin in the package: rollback still restarts" has "$CALLS" "shutdown -r now"
: > "$CALLS"; run_guard
check "no plugin in the package: the rollback boot is not a pass" [ "$(json "$S/pending.json" result)" = failed-after-rollback ]
new_env; stage_pending rb-1 "{\"result\": \"rolled-back\", \"recovery_expected\": \"$(sha256 "$REC/Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver" | cut -c1-12)\"}"
mkdir -p "$T/lib"; run_guard
check "rollback boot with the expected plugin missing on disk: failed" [ "$(json "$S/pending.json" result)" = failed-after-rollback ]

echo "== commands that hang cannot stop the rollback"
new_env; stage_pending hang-1 '{"timeout": 2}'; export STUB_STATE=$S STUB_IOREG_SLEEP=25 GUARD_CMD_TIMEOUT=1 GUARD_CAPTURE_BUDGET=3
START=$(date +%s); run_guard; END=$(date +%s)
check "ioreg hangs: the restart still comes" has "$CALLS" "shutdown -r now"
check "ioreg hangs: within a bounded time" [ $((END - START)) -lt 20 ]
check "ioreg hangs: recovery installed" [ -f "$T/install-ran" ]
unset STUB_IOREG_SLEEP

echo "== stage.sh"
stage() { ( cd "$T" && PATH="$T/bin:$PATH" bash "$HERE/stage.sh" "$@" ) > "$T/stage.out" 2>&1; SRC=$?; }
new_env; touch "$R/Library/LaunchDaemons/org.watchthelight.gpu-guard.plist"; export HOME=$T/home
PLUG=/Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver
stage st-1 "my label" "$REC" 30
check "stage: good recovery package accepted" [ "$SRC" = 0 ]
check "stage: pending.json written" [ "$(json "$S/pending.json" attempt)" = st-1 ]
mkdir -p "$R/recovery/loose"; cp -r "$REC/." "$R/recovery/loose/"; chmod 775 "$R/recovery/loose"
stage st-2 "x" "$R/recovery/loose"
check "stage: a package others can write is refused" [ "$SRC" != 0 ] && has "$T/stage.out" "can be written by others" && [ "$(json "$S/pending.json" attempt)" = st-1 ]
check "stage: says how to fix it" has "$T/stage.out" "sudo cp -R"
mkdir -p "$R/recovery/nest"; cp -r "$REC/." "$R/recovery/nest/"; chmod 755 "$R/recovery/nest"; mkdir "$R/recovery/nest/lib"; : > "$R/recovery/nest/lib/h.sh"; chmod 666 "$R/recovery/nest/lib/h.sh"; chmod 755 "$R/recovery/nest/lib"
stage st-4 "x" "$R/recovery/nest"
check "stage: a writable file inside the package is refused" [ "$SRC" != 0 ] && has "$T/stage.out" "a file inside it" && [ "$(json "$S/pending.json" attempt)" = st-1 ]
mkdir -p "$R/other/pkg"; cp -r "$REC/." "$R/other/pkg/"; chmod 755 "$R/other" "$R/other/pkg"
stage st-5 "x" "$R/other/pkg"
check "stage: a package outside the recovery folder is refused" [ "$SRC" != 0 ] && has "$T/stage.out" "recovery folder" && [ "$(json "$S/pending.json" attempt)" = st-1 ]
mkdir -p "$R/recovery/np"; : > "$R/recovery/np/install.sh"; chmod 755 "$R/recovery/np" "$R/recovery/np/install.sh"
stage st-3 "x" "$R/recovery/np"
check "stage: a package without the plugin is refused" [ "$SRC" != 0 ] && has "$T/stage.out" "has no Library/GPUBundles"
stage "bad/label" "x" "$REC"
check "stage: a label with a slash is refused" [ "$SRC" != 0 ]

echo "== install.sh, upgrade from 0.1.x"
new_env; export STUB_ROOT_ID=1
for c in install launchctl chown; do :; done
cat > "$T/bin/install" <<'X'
#!/bin/bash
while [ "${1:-}" = -m ] || [ "${1:-}" = -o ] || [ "${1:-}" = -g ]; do shift 2; done
cp "$1" "$2"
X
chmod 755 "$T/bin/install"
printf 'GUARD_USER=%s\nGUARD_LOG_DIR=/x\n' "$U" > "$R/usr/local/etc/gpu-guard.conf"; chmod 644 "$R/usr/local/etc/gpu-guard.conf"
echo old > "$R/usr/local/bin/gpu-guard"; rm -f "$R/conf"
export SUDO_USER=$U
( cd "$HERE" && PATH="$T/bin:$PATH" bash ./install.sh ) > "$T/inst.out" 2>&1; IRC=$?
check "upgrade: exit 0" [ "$IRC" = 0 ]
check "upgrade: config moved to the root-owned folder" has "$R/Library/Application Support/gpu-guard/gpu-guard.conf" "GUARD_LOG_DIR=/x"
check "upgrade: old config gone" [ ! -e "$R/usr/local/etc/gpu-guard.conf" ]
check "upgrade: old guard gone" [ ! -e "$R/usr/local/bin/gpu-guard" ]
check "upgrade: new guard in place" [ -f "$R/Library/Application Support/gpu-guard/guard.sh" ]
check "upgrade: gpu-guard-ok still in /usr/local/bin" [ -f "$R/usr/local/bin/gpu-guard-ok" ]
check "upgrade: daemon reloaded" has "$CALLS" "launchctl bootstrap system"
check "upgrade: tells a pending attempt is refused" has "$T/inst.out" "upgraded from 0.1.x"
check "upgrade: the plist runs the new path" has "$HERE/org.watchthelight.gpu-guard.plist" "Application Support/gpu-guard/guard.sh"
# a config the user can write is not taken over
new_env; export STUB_ROOT_ID=1 SUDO_USER=$U; mkdir -p "$R/usr/local/etc"; chmod 777 "$R/usr/local/etc"
printf 'GUARD_USER=%s\ntouch "%s/pwned"\n' "$U" "$T" > "$R/usr/local/etc/gpu-guard.conf"
cat > "$T/bin/install" <<'X'
#!/bin/bash
while [ "${1:-}" = -m ] || [ "${1:-}" = -o ] || [ "${1:-}" = -g ]; do shift 2; done
cp "$1" "$2"
X
chmod 755 "$T/bin/install"; rm -f "$R/conf"
( cd "$HERE" && PATH="$T/bin:$PATH" bash ./install.sh ) > "$T/inst.out" 2>&1
check "user-writable old config: not copied" nothas "$R/Library/Application Support/gpu-guard/gpu-guard.conf" pwned
check "user-writable old config: says so" has "$T/inst.out" "NOT copied"
check "user-writable old config: new one has GUARD_USER" has "$R/Library/Application Support/gpu-guard/gpu-guard.conf" "GUARD_USER=$U"
unset STUB_ROOT_ID SUDO_USER

echo "== the screen capture is written where the user's screencapture can write"
# the capture is made in a folder only root can reach (mode 700), but screencapture runs as the user, so its target has to
# be the user's own folder; the stub records where it was told to write
rec_screen() { cat > "$T/bin/screencapture" <<'X'
#!/bin/bash
for a; do :; done
echo "$a" > "$STUB_T/screen.target"
echo png > "$a"
X
  chmod 755 "$T/bin/screencapture"; }
new_env; rec_screen; stage_pending scr-1; export STUB_ROOT_ID=1 STUB_DIALOG="button returned:Good, gave up:false" STUB_STATE=$S
run_guard
check "screen: the target is in the user's capture folder" [ "$(cat "$T/screen.target" 2>/dev/null)" = "$S/scr-1-login/screen.png" ]
check "screen: the target is not in the guard's own temporary folder" bash -c 'case "$(cat "$1")" in "$2"/*) exit 1 ;; esac' _ "$T/screen.target" "$T/tmp"
check "screen: screen.png is in the capture folder" [ -f "$S/scr-1-login/screen.png" ]
check "screen: the other files are there too" [ -f "$S/scr-1-login/kextstat.txt" ]
unset STUB_ROOT_ID
new_env; rec_screen; stage_pending scr-2 '{"timeout": 2}'; export STUB_DIALOG="button returned:Good, gave up:false" STUB_STATE=$S
GPU_GUARD_DRY=1 run_guard
check "screen, dry run: the capture stays in the temporary work folder" has "$T/screen.target" "/work/scr-2-login/screen.png"

echo "== the boot time must be read"
new_env; stage_pending bt-1; printf '#!/bin/bash\nexit 1\n' > "$T/bin/sysctl"; chmod 755 "$T/bin/sysctl"
echo "good 5 now" > "$S/ok-user"
run_guard
check "no boot time: refused with exit 1" [ "$RC" = 1 ] && has "$T/out.txt" "boot time"
check "no boot time: pending.json untouched" [ -z "$(json "$S/pending.json" started_boot)" ]
check "no boot time: no restart" nothas "$CALLS" shutdown
new_env; stage_pending bt-2; printf '#!/bin/bash\necho garbage\n' > "$T/bin/sysctl"; chmod 755 "$T/bin/sysctl"
echo "good 5 now" > "$S/ok-user"
run_guard
check "a boot time with no digits: refused, nothing is a confirmation" [ "$RC" = 1 ] && [ -z "$(json "$S/pending.json" result)" ]

echo "== the clock is corrected while the boot runs: it is still the same boot"
ID1=11111111-2222-4333-8444-555555555555; ID2=99999999-2222-4333-8444-555555555555; GOOD="button returned:Good, gave up:false"
new_env; stage_pending ck-1 '{"started_boot": 1001}'; export STUB_DIALOG=$GOOD STUB_STATE=$S
run_guard
check "boot time one second off: judged as this boot" [ "$(json "$S/pending.json" result)" = pass ]
check "boot time one second off: no restart" nothas "$CALLS" shutdown
new_env; stage_pending ck-2 '{"started_boot": 989, "timeout": 2}'; export STUB_STATE=$S
run_guard
check "boot time 11 seconds off, no id: another boot, rolled back" [ "$(json "$S/pending.json" result)" = rolled-back ]
new_env; stage_pending ck-3 "{\"started_boot\": 8200, \"started_session\": \"$ID1\"}"; export STUB_SESSION=$ID1 STUB_DIALOG=$GOOD STUB_STATE=$S
run_guard
check "clock two hours off, same boot id: judged as this boot" [ "$(json "$S/pending.json" result)" = pass ]
new_env; stage_pending ck-4 "{\"started_boot\": 1000, \"started_session\": \"$ID2\", \"timeout\": 2}"; export STUB_SESSION=$ID1 STUB_STATE=$S
run_guard
check "same boot time, another boot id: rolled back" [ "$(json "$S/pending.json" result)" = rolled-back ]
new_env; stage_pending ck-5 '{"staged_boot": 1001}'; export STUB_STATE=$S
run_guard
check "staged in this boot, one second off: waits for the restart" has "$T/out.txt" "waiting for the reboot"
new_env; stage_pending ck-6; export STUB_SESSION=$ID1 STUB_DIALOG=$GOOD STUB_STATE=$S
run_guard
check "the boot id is recorded" [ "$(json "$S/pending.json" started_session)" = "$ID1" ]
check "the boot id stays out of the log" nothas "$T/out.txt" "$ID1"

echo "== gpu-guard-ok after the clock was corrected"
new_env; stage_pending oc-1; export STUB_STATE=$S STUB_OKU="good 1001 2026-12-23 07:00:00"
run_guard
check "Good with a boot time one second off: counts" [ "$(json "$S/pending.json" result)" = pass ]
check "Good with a boot time one second off: no restart" nothas "$CALLS" shutdown
new_env; stage_pending oc-2 '{"timeout": 2}'; export STUB_STATE=$S STUB_OKU="good 989 2026-12-23 07:00:00"
run_guard
check "Good of another boot: does not count" [ "$(json "$S/pending.json" result)" = rolled-back ]
new_env; stage_pending oc-3; export STUB_SESSION=$ID1 STUB_STATE=$S STUB_OKU="good 8200 2026-12-23 07:00:00 $ID1"
run_guard
check "Good with the id of this boot, clock two hours off: counts" [ "$(json "$S/pending.json" result)" = pass ]
check "Good with the id of this boot: the id stays out of the reason and the log" nothas "$T/out.txt" "$ID1"
check "Good with the id of this boot: the reason has no id" [ "$(json "$S/pending.json" reason)" = "confirmed by the user (good 8200 2026-12-23 07:00:00)" ]
new_env; stage_pending oc-4 '{"timeout": 2}'; export STUB_SESSION=$ID1 STUB_STATE=$S STUB_OKU="good 1000 2026-12-23 07:00:00 $ID2"
run_guard
check "Good with the id of another boot: does not count" [ "$(json "$S/pending.json" result)" = rolled-back ]
new_env; stage_pending oc-5; export STUB_SESSION=$ID1
( PATH="$T/bin:$PATH" GPU_GUARD_STATE=$S bash "$HERE/gpu-guard-ok" ) > "$T/ok.out" 2>&1
check "gpu-guard-ok writes the boot time and the boot id" has "$S/ok-user" "^good 1000 .* $ID1\$"
unset STUB_SESSION STUB_OKU

echo "== kernel panics are in the list of crash reports (macOS 26 names them Kernel-*.panic)"
new_env; mkdir -p "$T/home/Library/Logs/DiagnosticReports"; : > "$T/home/Library/Logs/DiagnosticReports/Kernel-2026-12-20-101010.panic"; : > "$T/home/Library/Logs/DiagnosticReports/app-2026-12-20.ips"
stage_pending cr-1; export STUB_DIALOG=$GOOD STUB_STATE=$S
PATH="$T/bin:$PATH" run_guard      # the guard asks dscl for the home folder before it sets its own PATH
check "crashes.txt lists the panic" has "$S/cr-1-login/crashes.txt" "Kernel-2026-12-20-101010.panic"
check "crashes.txt still lists the .ips" has "$S/cr-1-login/crashes.txt" "app-2026-12-20.ips"

echo "== the log folder must not let a user rename it, and the log has one name"
pk() { # MODE TRUST_UID [link]: accept or refuse for a folder x inside a parent with this mode
  local d
  rm -r "$BASE/pk" 2>/dev/null; mkdir -p "$BASE/pk/real/x"; chmod "$1" "$BASE/pk/real"
  d=$BASE/pk/real/x
  if [ "${3:-}" = link ]; then ln -s "$BASE/pk/real" "$BASE/pk/lnk"; d=$BASE/pk/lnk/x; fi
  if [ "${3:-}" = slash ]; then d=$d/; fi
  if [ "${3:-}" = slashes ]; then d=$d//; fi
  ( ROOTDIR=$BASE/none; GUARD_TRUST_UID=$2; eval "$(sed -n '/^# --- trust checks ---/,/^# --- end trust checks ---/p' "$HERE/guard.sh")"; parent_ok "$d" && echo accept || echo refuse )
}
check "parent: owned by root, 755: accepted" [ "$(pk 755 "$UIDN")" = accept ]
check "parent: owned by root, sticky 1777 (like /Users/Shared): accepted" [ "$(pk 1777 "$UIDN")" = accept ]
check "parent: 777 without sticky: refused" [ "$(pk 777 "$UIDN")" = refuse ]
check "parent: 775: refused" [ "$(pk 775 "$UIDN")" = refuse ]
check "parent: owned by somebody else, 755: refused" [ "$(pk 755 99999)" = refuse ]
check "parent: owned by somebody else, sticky 1777: refused" [ "$(pk 1777 99999)" = refuse ]
check "parent: a link: refused" [ "$(pk 755 "$UIDN" link)" = refuse ]
check "parent: 777 without sticky, name with a trailing slash: refused" [ "$(pk 777 "$UIDN" slash)" = refuse ]
check "parent: 777 without sticky, name with two trailing slashes: refused" [ "$(pk 777 "$UIDN" slashes)" = refuse ]
check "parent: 755 owned by root, name with a trailing slash: accepted" [ "$(pk 755 "$UIDN" slash)" = accept ]
new_env; chmod 777 "$R"; stage_pending lp-1
run_guard
check "log folder in a 777 folder: no log written, the guard still runs" [ ! -e "$R/log/gpu-guard.log" ] && [ -n "$(json "$S/pending.json" started_boot)" ]
new_env; chmod 1777 "$R"; stage_pending lp-2
run_guard
check "log folder in a sticky folder: log written" has "$R/log/gpu-guard.log" "guard start"
new_env; stage_pending lp-3
run_guard
check "log folder in a 755 folder of root: log written" has "$R/log/gpu-guard.log" "guard start"
new_env; stage_pending hl-1; echo VICTIM > "$T/victim"; chmod 600 "$T/victim"; ln "$T/victim" "$R/log/gpu-guard.log"
run_guard
check "log is a hard link: the file behind it is untouched" [ "$(cat "$T/victim")" = VICTIM ] && [ "$(ls -l "$T/victim" | cut -c1-10)" = -rw------- ]
check "log is a hard link: the guard still ran" [ -n "$(json "$S/pending.json" started_boot)" ]

echo "== the recovery package must sit under the recovery folder"
new_env; mkdir -p "$R/other/pkg"; cp -r "$REC/." "$R/other/pkg/"; chmod 755 "$R/other" "$R/other/pkg"
stage_pending rr-1 "{\"timeout\": 2, \"recovery\": \"$R/other/pkg\"}"; run_guard
check "package outside the recovery folder: install.sh not run" [ ! -e "$T/install-ran" ]
check "package outside the recovery folder: stuck, says why, no restart" bash -c '[ "$1" = stuck ] && grep -q "recovery folder" "$2" && ! grep -q shutdown "$3"' _ "$(json "$S/pending.json" result)" "$T/out.txt" "$CALLS"
new_env; stage_pending rr-2 "{\"timeout\": 2, \"recovery\": \"$R/recovery/../recovery/good\"}"; run_guard
check "package path with ..: refused" [ ! -e "$T/install-ran" ] && [ "$(json "$S/pending.json" result)" = stuck ]
new_env; printf 'GUARD_USER=%s\n' "$U" > "$R/conf"
APPREC="$R/Library/Application Support/gpu-guard/recovery"; mkdir -p "$APPREC"; chmod 755 "$APPREC"; cp -r "$REC" "$APPREC/pkg"; chmod 755 "$APPREC/pkg"
stage_pending rr-3 "{\"timeout\": 2, \"recovery\": \"$APPREC/pkg\"}"; run_guard
check "default recovery folder: a package there is used" [ -f "$T/install-ran" ] && has "$CALLS" "shutdown -r now"
new_env; printf 'GUARD_USER=%s\n' "$U" > "$R/conf"; stage_pending rr-4 '{"timeout": 2}'; run_guard
check "default recovery folder: a package elsewhere is refused" [ ! -e "$T/install-ran" ] && [ "$(json "$S/pending.json" result)" = stuck ]

echo "== the check of the recovery package has a time limit"
new_env; stage_pending tf-1 '{"timeout": 2}'; export STUB_FIND_SLEEP=25 GUARD_CMD_TIMEOUT=1 GUARD_CAPTURE_BUDGET=5
cat > "$T/bin/find" <<'X'
#!/bin/bash
[ -z "${STUB_FIND_SLEEP:-}" ] || sleep "$STUB_FIND_SLEEP"
exec /usr/bin/find "$@"
X
chmod 755 "$T/bin/find"
START=$(date +%s); run_guard; END=$(date +%s)
check "find hangs: the check ends in bounded time" [ $((END - START)) -lt 20 ]
check "find hangs: the package is not trusted, install.sh not run" [ ! -e "$T/install-ran" ] && [ "$(json "$S/pending.json" result)" = stuck ]
unset STUB_FIND_SLEEP

echo "== install.sh: old links in the log folder go"
new_env; export STUB_ROOT_ID=1 SUDO_USER=$U
cat > "$T/bin/install" <<'X'
#!/bin/bash
while [ "${1:-}" = -m ] || [ "${1:-}" = -o ] || [ "${1:-}" = -g ]; do shift 2; done
cp "$1" "$2"
X
chmod 755 "$T/bin/install"; rm -f "$R/conf"
mkdir -p "$R/Users/Shared/gpu-guard"; echo V > "$T/victim"
ln -s "$T/victim" "$R/Users/Shared/gpu-guard/gpu-guard.log"; ln "$T/victim" "$R/Users/Shared/gpu-guard/gpu-guard.out"; mkdir "$R/Users/Shared/gpu-guard/sub"
( cd "$HERE" && PATH="$T/bin:$PATH" bash ./install.sh ) > "$T/inst.out" 2>&1; IRC=$?
check "install: exit 0 (a folder in the log folder does not stop it)" [ "$IRC" = 0 ]
check "install: a linked log and a hard-linked .out are removed" bash -c 'cd "$1"; [ ! -e gpu-guard.log ] && [ ! -L gpu-guard.log ] && [ ! -e gpu-guard.out ]' _ "$R/Users/Shared/gpu-guard"
check "install: the file behind them is untouched" [ "$(cat "$T/victim")" = V ]
unset STUB_ROOT_ID SUDO_USER

echo "== the trust code in guard.sh and lib.sh is the same"
a=$(sed -n '/^# --- trust checks ---/,/^# --- end trust checks ---/p' "$HERE/guard.sh"); b=$(sed -n '/^# --- trust checks ---/,/^# --- end trust checks ---/p' "$HERE/lib.sh")
check "lib.sh equals guard.sh" [ -n "$a" ] && [ "$a" = "$b" ]

echo
echo "$((N - FAILS)) of $N passed"
[ "$FAILS" = 0 ]
