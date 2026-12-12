# shellcheck shell=bash
# Shared by hook.sh, ctl.sh, heat-gate.sh, cmd.sh and bin/carry-on.

CO="${CARRY_ON_HOME:-$HOME/.carry-on}"
CONFIG="${CARRY_ON_CONFIG:-$HOME/.config/carry-on/config}"
PROJECTS="${CARRY_ON_PROJECTS:-$HOME/.config/carry-on/projects}"
LOG="${CARRY_ON_LOG:-$HOME/Library/Logs/carry-on.log}"

# Defaults; every one is documented in config.example.
IDLE_MINUTES=10
WAITING_CAP_MIN=30
BUSY_STALE_MIN=60
BUSY_HARD_CAP_H=8
BATTERY_FLOOR=20
CHARGER_MODE=0
BATT_NORMAL=38 BATT_WARM=40 BATT_HOT=45 BATT_CRIT=48
CPU_NORMAL=85 CPU_WARM=90 CPU_HOT=95 CPU_SUSTAIN_S=120
CLOSED_HEAT_OFFSET=2
COOLDOWN_MAX_MIN=10
ALERT_GAP_S=300
ALERTS=closed
NTFY_SERVER=https://ntfy.sh
NTFY_TOPIC=
NTFY_TOKEN=
NTFY_IDEAS_TOPIC=
NTFY_CONTROL_TOPIC=
INBOX_SECRET=
INBOX_MIN_BATTERY=50
RC_PROJECTS=
RC_SPAWN=worktree
LIMIT_AWAKE_H=5
AUTO_CONTINUE_PROJECTS=
CLOUD_WATCH=0
CLOUD_BRANCH_PREFIX=claude/
HOTSPOT_SSID=
HARD_PAUSE=0
# shellcheck disable=SC1090
[ -f "$CONFIG" ] && . "$CONFIG"

mkdir -p "$CO/sessions" "$CO/alerts" "$(dirname "$LOG")"

now() { date +%s; }
mtime() { stat -f %m "$1" 2>/dev/null || echo 0; }

log() {
  if [ "$(stat -f %z "$LOG" 2>/dev/null || echo 0)" -gt 1048576 ]; then mv -f "$LOG" "$LOG.1"; fi
  echo "$(date '+%F %T') $*" >> "$LOG"
}

# notify MESSAGE: push to ntfy now. Messages carry only states and numbers, never prompts or file names.
notify() {
  local auth=()
  [ -n "$NTFY_TOPIC" ] || return 0
  [ -n "$NTFY_TOKEN" ] && auth=(-H "Authorization: Bearer $NTFY_TOKEN")
  # Not backgrounded: launchd kills a job's leftover processes when it exits, which dropped alerts.
  curl -fsS -m 8 "${auth[@]}" -H "Title: Carry-on" -d "$1" "$NTFY_SERVER/$NTFY_TOPIC" >/dev/null 2>&1
  return 0
}

# alert TYPE MESSAGE: log, and notify at most once per type every ALERT_GAP_S.
alert() {
  local f="$CO/alerts/$1"
  log "alert $1: $2"
  [ $(( $(now) - $(mtime "$f") )) -lt "$ALERT_GAP_S" ] && return 0
  touch "$f"
  notify "$2"
}

# alert_once KEY MESSAGE: once per KEY (put the state's timestamp in it). ctl prunes old keys.
alert_once() {
  local f="$CO/alerts/once-$1"
  [ -e "$f" ] && return 0
  touch "$f"; log "alert $1: $2"; notify "$2"
}

# project_dir NAME: the folder for a listed project, or nothing.
project_dir() {
  local d
  [[ $1 =~ ^[A-Za-z0-9_-]+$ ]] || return 1
  # case-insensitive: phone keyboards capitalise the first letter
  d=$(awk -F' *= *' -v n="$1" 'tolower($1) == tolower(n) { print $2; exit }' "$PROJECTS" 2>/dev/null)
  d=${d/#\~/$HOME}
  [ -n "$d" ] && [ -d "$d" ] && echo "$d"
}

# Session file: "<state> <epoch> <claude pid|-> <limit reset epoch|-> <cwd>"
read_session() {
  read -r S_STATE S_TS S_PID S_RESET S_CWD < "$1"
  [ "$S_PID" = - ] && S_PID=
  [ "$S_RESET" = - ] && S_RESET=
  return 0
}

# tmux pane (session:window.pane) whose process is this claude pid or its parent shell.
tmux_target() {
  local pp; pp=$(ps -o ppid= -p "$1" 2>/dev/null | tr -d ' ')
  tmux list-panes -a -F '#{pane_pid} #{session_name}:#{window_index}.#{pane_index}' 2>/dev/null \
    | awk -v a="$1" -v b="${pp:-x}" '$1 == a || $1 == b { print $2; exit }'
}

# Is this cwd inside one of the AUTO_CONTINUE_PROJECTS?
auto_continue_ok() {
  local n d
  for n in $AUTO_CONTINUE_PROJECTS; do
    d=$(project_dir "$n") || continue
    case "$1/" in "$d"/*) return 0 ;; esac
  done
  return 1
}

# Hard pause (HARD_PAUSE=1): SIGSTOP the busy tool process trees under each claude, never claude
# itself, so Remote Control stays connected. Stopped pids are kept in $CO/stopped for SIGCONT.
claude_pids() {
  local f
  for f in "$CO"/sessions/*; do [ -f "$f" ] && read_session "$f" && [ -n "$S_PID" ] && echo "$S_PID"; done
}
hard_stop() {
  local roots pid
  roots=$(claude_pids | tr '\n' ' ')
  [ -n "$roots" ] || return 0
  # ponytail: "busy" = a direct child subtree using 5%+ CPU; idle MCP servers stay running.
  for pid in $(ps -A -o pid=,ppid=,%cpu= | awk -v roots="$roots" '
      BEGIN { n = split(roots, r, " "); for (i = 1; i <= n; i++) root[r[i]] = 1 }
      { p[$1] = $2; c[$1] = $3 }
      END {
        for (k in p) { x = k; top = ""; while (x > 1 && !(x in root)) { top = x; x = p[x] }
          if ((x in root) && top != "") { cpu[top] += c[k]; m[top] = m[top] " " k } }
        for (t in cpu) if (cpu[t] >= 5) print m[t]
      }'); do
    kill -STOP "$pid" 2>/dev/null && echo "$pid" >> "$CO/stopped"
  done
  [ -s "$CO/stopped" ] && log "hard pause: stopped $(sort -u "$CO/stopped" | wc -l | tr -d ' ') process(es)"
  return 0
}
hard_cont() {
  [ -s "$CO/stopped" ] || { rm -f "$CO/stopped"; return 0; }
  xargs kill -CONT < "$CO/stopped" 2>/dev/null
  log "hard pause: resumed $(sort -u "$CO/stopped" | wc -l | tr -d ' ') process(es)"
  rm -f "$CO/stopped"
}

# --- sensors (no root) ---
on_ac() { pmset -g batt | grep -q "AC Power"; }
batt_pct() { pmset -g batt | grep -oE '[0-9]+%' | head -1 | tr -d %; }
# Battery temperature in whole °C; ioreg reports hundredths. Empty if unreadable.
batt_temp() { ioreg -rn AppleSmartBattery -l 2>/dev/null | grep -oE '"Temperature" ?= ?[0-9]+' | head -1 | grep -oE '[0-9]+$' | awk '{printf "%d", $1/100}'; }
# Optional: macmon reads a private API and may break with macOS updates.
cpu_temp() { command -v macmon >/dev/null && macmon pipe -s 1 2>/dev/null | jq -r '.temp.cpu_temp_avg // empty' 2>/dev/null | cut -d. -f1; }
# 0 nominal, 1 moderate, 2 heavy (Serious), 3 trapping, 4 sleeping (Critical)
pressure() { notifyutil -g com.apple.system.thermalpressurelevel 2>/dev/null | awk '{print $2}'; }
lid_closed() { ioreg -r -k AppleClamshellState -d 1 2>/dev/null | grep -q '"AppleClamshellState" = Yes'; }
sleep_disabled() { pmset -g | awk '/SleepDisabled/{print $2; f=1} END{if(!f) print 0}'; }

# read_heat sets HEAT (0 normal, 1 warm, 2 hot, 3 critical), COOL (1 = back under the Normal line)
# and BT/CT/PR. Limits are a few degrees stricter with the lid shut.
read_heat() {
  local off=0 since="$CO/cpu_hot_since" lvl
  BT=$(batt_temp); CT=$(cpu_temp); PR=$(pressure)
  lid_closed && off=$CLOSED_HEAT_OFFSET
  HEAT=0 COOL=1
  if [ -z "$BT" ]; then
    HEAT=1 COOL=0   # no readable sensor counts as Warm
  else
    [ "$BT" -ge $((BATT_NORMAL - off)) ] && COOL=0
    [ "$BT" -ge $((BATT_WARM - off)) ] && HEAT=1
    [ "$BT" -ge $((BATT_HOT - off)) ] && HEAT=2
    [ "$BT" -ge $((BATT_CRIT - off)) ] && HEAT=3
  fi
  if [ -n "$CT" ]; then
    [ "$CT" -ge $((CPU_NORMAL - off)) ] && COOL=0
    if [ "$CT" -ge $((CPU_WARM - off)) ]; then
      [ -f "$since" ] || touch "$since"
      # ponytail: one "hot since" clock for both CPU levels; split them if Hot fires too early.
      if [ $(( $(now) - $(mtime "$since") )) -ge "$CPU_SUSTAIN_S" ]; then
        lvl=1; [ "$CT" -ge $((CPU_HOT - off)) ] && lvl=2
        [ "$lvl" -gt "$HEAT" ] && HEAT=$lvl
      fi
    else
      rm -f "$since"
    fi
  fi
  case "$PR" in
    2) COOL=0; [ "$HEAT" -lt 2 ] && HEAT=2 ;;
    3|4) COOL=0; HEAT=3 ;;
  esac
}

# Idle timer in minutes: one-off override if set, but no long timers without a heat sensor.
idle_minutes() {
  local m; m=$(cat "$CO/idle_minutes" 2>/dev/null)
  if [[ $m =~ ^[0-9]{1,3}$ ]] && [ -n "$(batt_temp)" ]; then echo "$m"; else echo "$IDLE_MINUTES"; fi
}

# Signature for inbox messages, computable by the iPhone Shortcuts "Generate Hash" action:
# SHA-256 hex of the six lines  secret, topic, timestamp, nonce, payload, secret  (no trailing newline).
# The secret on both ends stops length-extension forgeries without needing HMAC on the phone.
inbox_sig() { printf '%s\n%s\n%s\n%s\n%s\n%s' "$INBOX_SECRET" "$1" "$2" "$3" "$4" "$INBOX_SECRET" | shasum -a 256 | cut -d' ' -f1; }
