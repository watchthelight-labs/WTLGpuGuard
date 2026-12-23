#!/bin/bash
# <wtl> project: gpu-guard | file: install.sh | author: watchthelight </wtl>
# Install the GPU boot guard: sudo ./install.sh (from this folder, as the user who will confirm the boots).
# The guard and its config go to /Library/Application Support/gpu-guard/, a folder only root writes (0.1.x put them in
# /usr/local/bin and /usr/local/etc, which belong to the user on an Intel Mac with Homebrew). Writes gpu-guard.conf
# with GUARD_USER set to that user if there is none yet. Running it again upgrades: it moves a 0.1.x config over (only
# when root owned it and its folders), removes the old guard and config, and reloads the daemon.
# Undo:
#   sudo launchctl bootout system/org.watchthelight.gpu-guard
#   sudo rm /Library/LaunchDaemons/org.watchthelight.gpu-guard.plist /usr/local/bin/gpu-guard-ok
#   sudo rm -r "/Library/Application Support/gpu-guard"
#   sudo rm -f /usr/local/bin/gpu-guard /usr/local/etc/gpu-guard.conf      # only left over from 0.1.x
set -e
cd "$(dirname "$0")"
. ./lib.sh
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
APP="$ROOTDIR/Library/Application Support/gpu-guard"
CONF=$APP/gpu-guard.conf
OLDCONF=$ROOTDIR/usr/local/etc/gpu-guard.conf
LOGDIR=$ROOTDIR/Users/Shared/gpu-guard
for d in "$APP" "$LOGDIR"; do
  [ ! -L "$d" ] || { echo "refusing: $d is a symbolic link"; exit 1; }
  mkdir -p "$d"
  # the daemon writes its log and reads its config here: root's folder, whoever made it first
  chown root:wheel "$d"; chmod 755 "$d"
done
# a link, or a second name for another file, left in the log folder from before root owned it would make the daemon (or
# launchd, for the .out file) write to that other file: take such names out (rm removes the name, never the file behind it)
for f in "$LOGDIR"/*; do
  if [ -L "$f" ] || { [ -f "$f" ] && ! one_name "$f"; }; then rm -f "$f"; echo "removed $f (a link, or a file with a second name)"; fi
done
mkdir -p "$ROOTDIR/usr/local/bin"
if [ ! -f "$CONF" ]; then
  if [ -f "$OLDCONF" ] && trusted "$OLDCONF"; then
    cp "$OLDCONF" "$CONF"; rm -f "$OLDCONF"
    echo "moved $OLDCONF to $CONF"
  else
    [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ] || { echo "run with sudo from the user account that confirms the boots, or write $CONF first (see gpu-guard.conf.example)"; exit 1; }
    sed "s/^GUARD_USER=.*/GUARD_USER=$SUDO_USER/" gpu-guard.conf.example > "$CONF"
    echo "wrote $CONF (GUARD_USER=$SUDO_USER)"
    [ ! -e "$OLDCONF" ] || echo "NOT copied: $OLDCONF (a user can write it or a folder above it, so the guard would not trust it). Read it, and put the settings you want into $CONF yourself, then delete it."
  fi
  chown root:wheel "$CONF"; chmod 644 "$CONF"
fi
install -m 755 -o root -g wheel guard.sh "$APP/guard.sh"
install -m 755 -o root -g wheel gpu-guard-ok "$ROOTDIR/usr/local/bin/gpu-guard-ok"
install -m 644 -o root -g wheel org.watchthelight.gpu-guard.plist "$ROOTDIR/Library/LaunchDaemons/org.watchthelight.gpu-guard.plist"
[ ! -e "$ROOTDIR/usr/local/bin/gpu-guard" ] || UPGRADED=1
rm -f "$ROOTDIR/usr/local/bin/gpu-guard"   # the 0.1.x guard, no longer run
launchctl bootout system/org.watchthelight.gpu-guard 2>/dev/null || true
launchctl bootstrap system "$ROOTDIR/Library/LaunchDaemons/org.watchthelight.gpu-guard.plist"
echo "installed $APP/guard.sh, /usr/local/bin/gpu-guard-ok and the LaunchDaemon (log: /Users/Shared/gpu-guard/gpu-guard.log)"
[ -z "${UPGRADED:-}" ] || echo "upgraded from 0.1.x: an attempt still pending from before is refused unless its recovery package is owned by root (see the README). Finish or clear it, and copy any setting you need from the old config into $CONF."
