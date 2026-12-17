#!/usr/bin/env bash
# Runs the native app for `task dev`, rebuilding and restarting it on source
# changes. Task's own watcher can start several runs when files are saved
# together, and the extra apps keep drawing on the terminal after quitting.
# Here one loop owns the app, so there is never more than one.
cd "$(dirname "$0")/.." || exit 1

app=""
stamp=$(mktemp) || exit 1

changed() { [ -n "$(find src build.zig -name '*.zig' -newer "$stamp" 2>/dev/null)" ]; }

# TERM rather than INT, which bash makes background commands ignore
stop_app() {
  [ -n "$app" ] || return
  kill -TERM "$app" 2>/dev/null
  wait "$app" 2>/dev/null
  app=""
}

trap 'stop_app; rm -f "$stamp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

while true; do
  touch "$stamp" # before the build, so that edits made during it count
  if zig build; then
    zig-out/bin/neo-zig "$@" </dev/tty &
    app=$!
    while kill -0 "$app" 2>/dev/null && ! changed; do sleep 0.3; done
    if ! kill -0 "$app" 2>/dev/null; then
      wait "$app"
      status=$?
      app=""
      exit "$status" # quit with q
    fi
    stop_app
  else
    echo "Build failed, waiting for changes (Ctrl+C to quit)"
    until changed; do sleep 0.3; done
  fi
done
