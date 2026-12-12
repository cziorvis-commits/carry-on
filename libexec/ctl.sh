#!/bin/bash
# Controller, run every 30 s by launchd. Decides whether lid-closed sleep should be off.
# Rule: awake while a session is busy or waiting (capped), and for the idle timer after the
# last one goes idle. Low battery, critical heat or any doubt means normal sleep.
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
BIN="$(dirname "$0")/../bin/carry-on"
t=$(now)
want=0 why="no active sessions" nsess=0 busy=0 imin=$(idle_minutes)

awake() { [ "$want" = 1 ] || why=$1; want=1; }
when() { date -r "$1" '+%a %H:%M'; }

# CPU % used by everything below a claude process (builds, tests). MCP servers idle near 0.
tree_cpu() {
  ps -A -o pid=,ppid=,%cpu= | awk -v root="$1" '
    { p[$1]=$2; c[$1]=$3 }
    END { for (k in p) { x=k; while (x > 1 && x != root) x=p[x]; if (x == root && k != root) s+=c[k] } printf "%d", s }'
}

# Type "please continue" into a tmux session that did not resume after a limit. Once a day at most.
nudge() {   # file id
  local pane mark="$CO/alerts/nudged-$2"
  [ $((t - $(mtime "$mark"))) -lt 86400 ] && return 1
  auto_continue_ok "$S_CWD" && [ -n "$S_PID" ] && pane=$(tmux_target "$S_PID") && [ -n "$pane" ] || return 1
  tmux send-keys -t "$pane" -l "please continue" && tmux send-keys -t "$pane" Enter || return 1
  touch "$mark"; echo "busy $t $S_PID - $S_CWD" > "$1"
  log "auto-continue: typed 'please continue' into $pane"
  notify "Usage limit reset: sent 'please continue' to session ${2:0:8}"
}

for f in "$CO"/sessions/*; do
  [ -f "$f" ] || continue
  read_session "$f"; id=${f##*/}
  [[ $S_TS =~ ^[0-9]+$ ]] || { rm -f "$f"; continue; }
  if [ -n "$S_PID" ] && ! kill -0 "$S_PID" 2>/dev/null; then
    rm -f "$f"; log "session $id ended without SessionEnd (pid $S_PID gone)"; continue
  fi
  nsess=$((nsess + 1)); age=$((t - S_TS))
  case $S_STATE in
    busy)
      busy=1
      if [ "$age" -lt $((BUSY_STALE_MIN * 60)) ]; then awake busy
      # ponytail: past an hour without a hook, stay up only if claude's children burn CPU (a long build).
      # An interrupted turn (no Stop hook) goes quiet and is released.
      elif [ -n "$S_PID" ] && [ "$age" -lt $((BUSY_HARD_CAP_H * 3600)) ] && [ "$(tree_cpu "$S_PID")" -ge 5 ]; then awake "long-running tool"
      fi ;;
    waiting)
      if [ "$age" -lt $((WAITING_CAP_MIN * 60)) ]; then awake "waiting for approval"
      else echo "expired $S_TS ${S_PID:--} - $S_CWD" > "$f"; alert waiting-expired "Still waiting for you after ${WAITING_CAP_MIN} min, Mac going to sleep"
      fi ;;
    idle)
      [ "$age" -lt $((imin * 60)) ] && awake "idle countdown (${imin} min)" ;;
    limit)
      # Seconds until the reset; unknown reset = assume the 5-hour window from when it hit.
      if [ -n "$S_RESET" ]; then left=$((S_RESET - t)); else left=$((5 * 3600 - age)); fi
      if [ -n "$S_RESET" ] && [ "$left" -gt 86400 ]; then
        # Weekly limit: alert only, so nothing runs unattended days later.
        echo "limit-off $S_TS ${S_PID:--} $S_RESET $S_CWD" > "$f"
        alert_once "limit-$id-$S_TS" "Weekly usage limit, resets $(when "$S_RESET"). Not continuing automatically."
      elif [ "$left" -lt -120 ]; then
        nudge "$f" "$id" || { echo "limit-off $S_TS ${S_PID:--} - $S_CWD" > "$f"
          alert_once "limit-$id-$S_TS" "Usage limit should have reset; continue session ${id:0:8} from the Claude app"; }
      elif on_ac && [ "$left" -lt $((LIMIT_AWAKE_H * 3600)) ]; then
        awake "usage limit, waiting for reset"
      else
        alert_once "limit-$id-$S_TS" "Limit hit, resets $( [ -n "$S_RESET" ] && when "$S_RESET" || echo "within 5 h"). Mac may sleep (stays up only on the charger)."
      fi ;;
    stale)
      # The reset passed while the Mac slept, so Claude waits for Enter.
      nudge "$f" "$id" || { echo "limit-off $S_TS ${S_PID:--} - $S_CWD" > "$f"
        alert_once "stale-$id-$S_TS" "Usage limit reset while the Mac slept; continue session ${id:0:8} from the Claude app"; } ;;
  esac
done

force=$(cat "$CO/force" 2>/dev/null)
if [[ $force =~ ^[0-9]+$ ]] && [ "$t" -lt "$force" ]; then awake "manual keep-awake"; else rm -f "$CO/force"; fi

if on_ac; then
  [ "$CHARGER_MODE" = 1 ] && awake "charger mode"
elif [ "$want" = 1 ] && pct=$(batt_pct) && [ "${pct:-0}" -lt "$BATTERY_FLOOR" ]; then
  want=0 why="battery under ${BATTERY_FLOOR}%"
  alert low-battery "Battery under ${BATTERY_FLOOR}%, Mac going to sleep"
fi

# Heat is only Carry-on's business while it is the reason the Mac is awake.
critical=0
if [ "$want" = 1 ]; then
  read_heat
  ack=0; [ $((t - $(mtime "$CO/heat_ack"))) -lt 900 ] && ack=1
  if [ "$HEAT" -ge 3 ]; then
    want=0 why="critical heat" critical=1
    alert critical "Critical heat (battery ${BT:-?}°C), forcing sleep"
  elif [ "$HEAT" -ge 2 ] && [ "$ack" = 0 ] && [ ! -f "$CO/cooldown" ]; then
    echo auto > "$CO/cooldown"
    alert hot "Hot (battery ${BT:-?}°C, CPU ${CT:-?}°C): Claude's tool calls paused until it cools"
  elif [ "$HEAT" -ge 1 ] && [ "$ack" = 0 ]; then
    alert warm "Warm (battery ${BT:-?}°C, CPU ${CT:-?}°C). Reply: pause, keepgoing or sleep"
  fi
  if [ "$COOL" = 1 ] && [ "$(cat "$CO/cooldown" 2>/dev/null)" = auto ]; then
    rm -f "$CO/cooldown"; log "cooled down, tool calls resume"
  fi
fi
# Hard pause follows the cooldown file both ways; resume always wins.
if [ -e "$CO/cooldown" ]; then [ "$HARD_PAUSE" = 1 ] && hard_stop; else hard_cont; fi

# Phone hotspot fallback: work is running but the internet is gone for 60 s.
if [ -n "$HOTSPOT_SSID" ] && [ "$busy" = 1 ] && [ "$want" = 1 ]; then
  if ping -c 1 -t 3 1.1.1.1 >/dev/null 2>&1; then rm -f "$CO/offline_since"
  else
    [ -e "$CO/offline_since" ] || touch "$CO/offline_since"
    if [ $((t - $(mtime "$CO/offline_since"))) -ge 60 ] && [ $((t - $(mtime "$CO/hotspot_tried"))) -ge 120 ]; then
      touch "$CO/hotspot_tried"
      dev=$(networksetup -listallhardwareports | awk '/Wi-Fi/ { getline; print $2; exit }')
      pw=$(security find-generic-password -s carry-on-hotspot -a "$HOTSPOT_SSID" -w 2>/dev/null)
      # ponytail: the password is briefly visible in ps to other local users; fine on a one-user Mac.
      networksetup -setairportnetwork "${dev:-en0}" "$HOTSPOT_SSID" ${pw:+"$pw"} >/dev/null 2>&1
      log "offline 60 s, tried joining hotspot"
    fi
  fi
fi

# Apply. ctl is the only writer of the flag apart from the watchdog's boot and emergency resets.
actual=$(sleep_disabled)
applied=$(cat "$CO/applied" 2>/dev/null || echo 0)
if [ "$applied" = 1 ] && [ "$actual" = 0 ]; then
  echo 0 > "$CO/applied"; applied=0; log "flag was cleared outside ctl (boot, watchdog or another app)"
fi
if [ "$applied" = 0 ] && [ "$actual" = 1 ]; then
  alert foreign "Lid-sleep flag was set by another app; Carry-on is leaving it alone"
elif [ "$want" != "$applied" ]; then
  echo "$want" > "$CO/applied"   # intent first: a crash here can never strand the flag on
  sudo -n /usr/bin/pmset -a disablesleep "$want" >/dev/null 2>&1
  log "disablesleep $want ($why)"
  if [ "$(sleep_disabled)" != "$want" ]; then
    alert mismatch "pmset did not take disablesleep $want; run carry-on doctor"
  fi
  [ "$want" = 0 ] && rm -f "$CO/idle_minutes"   # a long timer never carries over
fi
[ "$critical" = 1 ] && lid_closed && pmset sleepnow >/dev/null 2>&1

printf '%s\n%s\n%s\n' "$want" "$why" "$nsess" > "$CO/status"
echo "$t" > "$CO/heartbeat"

# Side jobs, after the heartbeat so they can never delay it.
find "$CO/alerts" -type f -mtime +2 -delete 2>/dev/null
[ -n "$RC_PROJECTS" ] && "$BIN" rc ensure >/dev/null 2>&1
if [ "$CLOUD_WATCH" = 1 ] && [ $((t - $(mtime "$CO/cloud_checked"))) -ge 1800 ]; then
  touch "$CO/cloud_checked"; "$BIN" cloud check >/dev/null 2>&1 &
fi
exit 0
