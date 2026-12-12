#!/bin/bash
# Idea inbox and phone control over ntfy. launchd runs it every 10 s while the Mac is awake.
# It polls (since the last message ID) instead of streaming, so sleep can't break a connection
# and anything sent while the Mac slept is picked up on wake.
#
# Every message: first line "<unix time> <nonce> <signature>", the rest is the payload
# (see inbox_sig in common.sh). Ideas topic payload: project name, then the prompt.
# Control topic payload: one command, e.g. "timer 45".
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
[ -n "$NTFY_IDEAS_TOPIC" ] && [ -n "$NTFY_CONTROL_TOPIC" ] || exit 0
[ "${#INBOX_SECRET}" -ge 32 ] || exit 0   # doctor reports this
LIB="$(dirname "$0")"
seen="$CO/inbox_seen"; last="$CO/inbox_last"
mkdir -p "$CO/queue"
t=$(now)

# ntfy's own receive time decides freshness, so a phone clock or time-zone slip can't break it.
# The phone's timestamp only bounds replays, together with the nonce list kept for 3 days.
verify() {   # topic, ntfy time, body; sets PAYLOAD and NONCE
  local topic=$1 rtime=$2 head ts tsec sig max=600
  head=$(head -n 1 <<< "$3"); PAYLOAD=$(tail -n +2 <<< "$3")
  read -r ts NONCE sig <<< "$head"
  sig=$(tr 'A-F' 'a-f' <<< "$sig")   # Shortcuts may give upper-case hex
  [[ $ts =~ ^([0-9]{9,11}|[0-9]{14})$ && $NONCE =~ ^[A-Za-z0-9]{8,64}$ && $sig =~ ^[0-9a-f]{64}$ ]] || return 1
  [ "$topic" = "$NTFY_IDEAS_TOPIC" ] && max=86400
  [ $((t - rtime)) -le "$max" ] || { log "inbox: dropped stale message on $topic"; return 1; }
  tsec=$ts   # Shortcuts can't do Unix time, so they send yyyyMMddHHmmss in the phone's local time
  if [ ${#ts} -eq 14 ]; then tsec=$(date -j -f %Y%m%d%H%M%S "$ts" +%s 2>/dev/null) || return 1; fi
  [ $((tsec > rtime ? tsec - rtime : rtime - tsec)) -le 86400 ] || return 1
  grep -q " $NONCE\$" "$seen" 2>/dev/null && return 1
  # ntfy trims trailing whitespace after the phone has signed, and iPhone keyboards often leave a space.
  # ponytail: only one trailing space or newline is recovered; longer runs still fail.
  local s ok=""
  for s in "" " " $'\n'; do [ "$(inbox_sig "$topic" "$ts" "$NONCE" "$PAYLOAD$s")" = "$sig" ] && { ok=1; break; }; done
  [ -n "$ok" ] || return 1
  echo "$rtime $NONCE" >> "$seen"
}

can_start() {   # sets WHY when it can't
  if ! on_ac && p=$(batt_pct) && [ "${p:-0}" -le "$INBOX_MIN_BATTERY" ]; then WHY="battery at or under ${INBOX_MIN_BATTERY}%"; return 1; fi
  read_heat; [ "$HEAT" = 0 ] || { WHY="Mac is warm"; return 1; }
  [ ! -e "$CO/cooldown" ] || { WHY="paused"; return 1; }
  tmux ls 2>/dev/null | grep -q '^idea-' && { WHY="another idea is still running"; return 1; }
  return 0
}

start_next() {
  local q project prompt n
  q=$(find "$CO/queue" -type f | sort | head -n 1)
  [ -n "$q" ] || return 0
  can_start || return 1
  project=$(head -n 1 "$q"); prompt=$(tail -n +2 "$q"); rm -f "$q"
  n=$(( $(cat "$CO/idea_n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$CO/idea_n"
  if CO_SESSION="idea-$n" CO_TITLE="Idea $n" "$LIB/../bin/carry-on" run "$project" "$prompt" >/dev/null 2>&1; then
    notify "Idea $n started in $project; open it in the Claude app under Code"
  else
    notify "Idea $n could not start in $project (unknown project or tmux missing)"
  fi
}

auth=(); [ -n "$NTFY_TOKEN" ] && auth=(-H "Authorization: Bearer $NTFY_TOKEN")
since=$(cat "$last" 2>/dev/null)
# First run: start from now, and remember it, so nothing posted between polls is skipped.
[ -n "$since" ] || { since=$t; echo "$t" > "$last"; }
msgs=$(curl -fsS -m 20 "${auth[@]}" "$NTFY_SERVER/$NTFY_IDEAS_TOPIC,$NTFY_CONTROL_TOPIC/json?poll=1&since=$since") || msgs=

while read -r id topic rtime b64; do
  [ -n "$id" ] || continue
  echo "$id" > "$last"
  body=$(base64 -D <<< "$b64")
  verify "$topic" "$rtime" "$body" || { log "inbox: rejected message $id on $topic"; continue; }
  if [ "$topic" = "$NTFY_CONTROL_TOPIC" ]; then
    log "inbox: control '$PAYLOAD'"
    [ "$PAYLOAD" = sleep ] && notify "Going to sleep"
    out=$(SSH_ORIGINAL_COMMAND="$PAYLOAD" "$LIB/cmd.sh" 2>&1)
    [ "$PAYLOAD" = sleep ] || notify "$out"
  else
    project=$(head -n 1 <<< "$PAYLOAD" | tr -d '[:space:]'); prompt=$(tail -n +2 <<< "$PAYLOAD")
    if [[ ! $project =~ ^[A-Za-z0-9_-]+$ ]] || [ -z "$prompt" ]; then notify "Idea rejected: first line must be a project name, then the prompt"; continue; fi
    project_dir "$project" > /dev/null || { notify "Idea rejected: '$project' is not in your projects list"; continue; }
    printf '%s\n%s\n' "$project" "$prompt" > "$CO/queue/$t-$NONCE"
    log "inbox: idea queued for $project"
    start_next || notify "Idea for $project queued: $WHY"
  fi
done < <(jq -r 'select(.event == "message") | "\(.id) \(.topic) \(.time) \(.message | @base64)"' <<< "$msgs" 2>/dev/null)

start_next   # drain the queue once conditions allow
awk -v cut=$((t - 259200)) '$1 >= cut' "$seen" > "$seen.tmp" 2>/dev/null && mv -f "$seen.tmp" "$seen"
exit 0
