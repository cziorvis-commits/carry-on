#!/bin/bash
# Called by Claude Code hooks with the hook's JSON on stdin:
#   hook.sh busy|waiting|idle|end           working, needs approval, turn done, session over
#   hook.sh limit                           StopFailure rate_limit: stopped on a usage limit
#   hook.sh resumed|stale|limit-off         quota_auto_resume_fired / _stale / _disabled
# Session file: "<state> <epoch> <claude pid|-> <limit reset epoch|-> <cwd>"
CO="${CARRY_ON_HOME:-$HOME/.carry-on}"
state=$1
start=$(date +%s)
IFS=$'\x1f' read -r sid cwd details < <(jq -r '[.session_id // "", .cwd // "", .error_details // ""] | join("\u001f")' 2>/dev/null)
sid=$(tr -cd 'A-Za-z0-9_-' <<< "$sid")
f="$CO/sessions/${sid:-unknown}"
mkdir -p "$CO/sessions"

if [ "$state" = end ]; then rm -f "$f"; exit 0; fi

# Find the claude process that owns this hook, so a crashed session can be spotted.
p=$PPID pid=
for _ in 1 2 3 4 5 6; do
  [ "$(basename "$(ps -o comm= -p "$p" 2>/dev/null)")" = claude ] && { pid=$p; break; }
  p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
  [ "${p:-1}" -le 1 ] && break
done

[ -f "$f" ] && read -r old ots _ < "$f"
reset=- msg=
case $state in
  # Async hooks can land out of order: never let a late busy overwrite a newer state.
  busy) [ -n "$old" ] && [ "$old" != busy ] && [ "${ots:-0}" -ge "$start" ] && exit 0 ;;
  # Keep the time waiting began, so the waiting cap is measured from the first prompt.
  waiting) [ "$old" = waiting ] && start=$ots
    msg="Claude needs you (session ${sid:0:8})" ;;
  idle) msg="Claude is done (session ${sid:0:8})" ;;
  # ponytail: the docs don't promise a reset time; use a unix time if error_details has one.
  limit) reset=$(grep -oE '\b1[0-9]{9}\b' <<< "$details" | head -n 1); reset=${reset:--} ;;
  resumed) state=busy; msg="Claude resumed after the usage limit (session ${sid:0:8})" ;;
  limit-off) msg="Usage limit: Claude won't continue on its own (session ${sid:0:8}). Continue from the Claude app once it resets." ;;
esac
echo "$state $start ${pid:--} $reset ${cwd:-?}" > "$f.tmp" && mv -f "$f.tmp" "$f"

if [ -n "$msg" ]; then
  # shellcheck source=common.sh
  . "$(dirname "$0")/common.sh"
  case $state in
    waiting|idle) { [ "$ALERTS" = always ] || lid_closed; } && alert "$state-${sid:0:8}" "$msg" ;;
    *) alert "$state-${sid:0:8}" "$msg" ;;
  esac
fi
exit 0
