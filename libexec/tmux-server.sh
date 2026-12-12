#!/bin/bash
# Run at login by "Carry-on tmux.app" (via local.carry-on.tmux). A tmux server started by a launchd job
# can't open ~/Documents (macOS waits forever on a prompt it never shows), so Claude sessions hang.
# Started from an app instead, the server and every session in it share the app's Documents access.
export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin
ls "$HOME/Documents" > /dev/null   # the first time, macOS asks once to allow Documents access
exec tmux ${CO_TMUX_SOCKET:+-L "$CO_TMUX_SOCKET"} start-server \; set -g exit-empty off
