#!/bin/bash
# Synchronous PreToolUse hook. While ~/.carry-on/cooldown exists, hold the tool call and check
# every 15 s. Deny it after COOLDOWN_MAX_MIN (capped at 10, inside the hook's 660 s timeout,
# because a hook that times out lets the call through).
CO="${CARRY_ON_HOME:-$HOME/.carry-on}"
[ -e "$CO/cooldown" ] || exit 0
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
max=$((COOLDOWN_MAX_MIN > 10 ? 600 : COOLDOWN_MAX_MIN * 60))
start=$(now)
while [ -e "$CO/cooldown" ]; do
  if [ $(( $(now) - start )) -ge "$max" ]; then
    alert cooldown-stop "Still cooling after $((max / 60)) min, Claude told to stop. Send resume when ready."
    echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Mac is cooling down, stop and wait for the user"}}'
    exit 0
  fi
  sleep 15
done
exit 0
