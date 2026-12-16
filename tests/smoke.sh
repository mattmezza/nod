#!/bin/sh
# Exercise the release in a separate X server and session bus.
set -eu
cd "$(dirname "$0")/.."
export LC_ALL=C
if [ "${1:-}" != --isolated ]; then
    for cmd in xvfb-run dbus-run-session gdbus dbus-send xrdb xwininfo; do
        command -v "$cmd" >/dev/null || { echo "Missing: $cmd" >&2; exit 1; }
    done
    exec xvfb-run -a -s '-screen 0 2560x1440x24 -noreset' dbus-run-session -- "$0" --isolated
fi
tmp=$(mktemp -d)
log=$tmp/nod.log
export XDG_CONFIG_HOME=$tmp/config
mkdir -p "$XDG_CONFIG_HOME/nod"
cat > "$XDG_CONFIG_HOME/nod/config.ini" <<'EOF'
[layout]
max_visible = 0

[normal]
accent = #79c0ff

[theme]
xresources_poll_ms = 250

[dnd]
muted_app = Muted App
muted_app = Quiet, Inc.
EOF
printf 'Xft.dpi: 144.5\n' | xrdb -nocpp -merge
./nod >"$log" 2>&1 &
daemon=$!
cleanup() {
    kill "$daemon" 2>/dev/null || true
    wait "$daemon" 2>/dev/null || true
    cat "$log"
    rm -rf "$tmp"
}
trap cleanup EXIT HUP INT TERM
call() {
    gdbus call --session --dest org.freedesktop.Notifications \
        --object-path /org/freedesktop/Notifications \
        --method "org.freedesktop.Notifications.$@"
}
card_height() {
    for attempt in $(seq 30); do
        height=$(xwininfo -name nod 2>/dev/null | awk -v width="$1" -v x="$2" -v y="$3" '
            $1 == "Width:" { w = $2 }
            $1 == "Height:" { h = $2 }
            $1 == "Absolute" && $3 == "X:" { left = $4 }
            $1 == "Absolute" && $3 == "Y:" { top = $4 }
            $1 == "Map" && $2 == "State:" { mapped = ($3 == "IsViewable") }
            END { if (mapped && w == width && left == x && top == y) print h }
        ')
        if [ -n "$height" ]; then printf '%s\n' "$height"; return; fi
        sleep 0.2
    done
    echo "Expected a visible nod window of width $1 at $2,$3" >&2
    xwininfo -name nod >&2 || :
    return 1
}
ready=0
for attempt in 1 2 3 4 5 6 7 8 9 10; do
    if info=$(call GetServerInformation 2>/dev/null); then ready=1; break; fi
    sleep 0.2
done
[ "$ready" = 1 ] || { echo 'Daemon did not start' >&2; exit 1; }
grep -Fq 'invalid value for [layout] max_visible' "$log"
version=$(sed -n 's/^VERSION = //p' config.mk)
case "$info" in *"'$version'"*) ;; *) echo "Wrong server version: $info"; exit 1 ;; esac
case "$(./nod-send --version)" in *"$version"*) ;; *) exit 1 ;; esac
case "$(call GetCapabilities)" in *"'body', 'actions'"*) ;; *) exit 1 ;; esac
id=$(./nod-send -p -t 0 'Release smoke test' 'Persistent notification')
case "$id" in ''|*[!0-9]*) echo "Invalid notification ID: $id"; exit 1 ;; esac
fractional_height=$(card_height 753 1787 57)
printf 'Xft.dpi: 384\n' | xrdb -nocpp -merge
high_dpi_height=$(card_height 2000 508 152)
[ "$high_dpi_height" -ge "$((fractional_height * 2))" ]
xrdb -remove
kill -USR1 "$daemon"
default_height=$(card_height 500 2047 38)
[ "$default_height" -lt "$fractional_height" ]
[ "$(./nod-send -p -r "$id" 'Updated notification' 'Replacement')" = "$id" ]
call CloseNotification "$id" >/dev/null
./nod-send -a 'MUTED APP' 'Muted by config'
./nod-send -a 'Quiet, Inc.' 'Also muted by config'
[ "$(./nod-dnd off)" = off ]
[ "$(./nod-dnd on)" = on ]
[ "$(./nod-dnd status)" = on ]
./nod-send -u critical 'Suppressed during DND' 'Critical notifications respect DND'
./nod-send --transient 'Transient during DND'
history=$(gdbus call --session --dest org.freedesktop.Notifications \
    --object-path /org/freedesktop/Notifications --method org.nod.History.List)
case "$history" in *'Suppressed during DND'*) ;; *) echo 'Missing notification history'; exit 1 ;; esac
case "$history" in *'Transient during DND'*) echo 'Stored a transient notification'; exit 1 ;; esac
case "$history" in *'Muted by config'*|*'Also muted by config'*) echo 'Stored a muted notification'; exit 1 ;; esac
[ "$(./nod-dnd)" = off ]
printf 'nod.background: #102030\nnod.foreground: #ffffff\n' | xrdb -merge
kill -USR1 "$daemon"
./nod-send -t 100 'After theme reload' 'Daemon remains responsive'
kill -0 "$daemon"
echo "PASS: nod $version server, config, capabilities, send, replace, close, DND, DPI scaling and theme reload"
