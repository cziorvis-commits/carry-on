#!/bin/bash
# Plain-bash tests with fake pmset, sudo, ioreg, notifyutil and sysctl. Touches nothing real.
# Run: tests/test.sh
cd "$(dirname "$0")/.." || exit 1
R=$PWD; W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
F="$W/fake"; mkdir -p "$F/bin"
export CARRY_ON_HOME="$W/co" CARRY_ON_CONFIG="$W/config" CARRY_ON_LOG="$W/log" FAKE="$F"
export PATH="$F/bin:/usr/bin:/bin:/usr/sbin:/sbin"
pass=0 failn=0

cat > "$F/bin/pmset" <<'EOF'
#!/bin/bash
case "$*" in
  "-g batt") cat "$FAKE/batt" ;;
  "-g") echo " sleep 1"; [ "$(cat "$FAKE/flag")" = 1 ] && echo " SleepDisabled 1" ;;
  "-a disablesleep "*) echo "$3" > "$FAKE/flag"; echo x >> "$FAKE/sudo_calls" ;;
  sleepnow) touch "$FAKE/slept" ;;
esac
EOF
cat > "$F/bin/sudo" <<'EOF'
#!/bin/bash
[ "$1" = -n ] && shift; exe=$(basename "$1"); shift; exec "$exe" "$@"
EOF
cat > "$F/bin/ioreg" <<'EOF'
#!/bin/bash
case "$*" in
  *AppleSmartBattery*) [ -s "$FAKE/btemp" ] && echo "  \"BatteryData\" = {\"Temperature\"=$(cat "$FAKE/btemp")00}" ;;
  *AppleClamshellState*) echo "  \"AppleClamshellState\" = $(cat "$FAKE/lid")" ;;
esac
EOF
printf '#!/bin/bash\necho "x $(cat "$FAKE/pressure")"\n' > "$F/bin/notifyutil"
printf '#!/bin/bash\necho "{ sec = $(cat "$FAKE/wake"), usec = 0 }"\n' > "$F/bin/sysctl"
printf '#!/bin/bash\ntrue\n' > "$F/bin/logger"
printf '#!/bin/bash\n[ "$1" = -n ] && echo "Current pressure level: $(cat "$FAKE/pm")"\n' > "$F/bin/powermetrics"
chmod +x "$F"/bin/*

reset() {
  rm -rf "$CARRY_ON_HOME"; mkdir -p "$CARRY_ON_HOME/sessions"; : > "$CARRY_ON_CONFIG"
  echo 0 > "$F/flag"; echo 30 > "$F/btemp"; echo No > "$F/lid"; echo 0 > "$F/pressure"
  rm -f "$F/slept" "$F/sudo_calls"; ac
}
ac() { echo "Now drawing from 'AC Power'
 -InternalBattery-0 (id=1)	80%; charging; present: true" > "$F/batt"; }
battery() { echo "Now drawing from 'Battery Power'
 -InternalBattery-0 (id=1)	$1%; discharging; present: true" > "$F/batt"; }
sess() { echo "$2 $(( $(date +%s) - $3 )) ${4:-$$}" > "$CARRY_ON_HOME/sessions/$1"; }  # id state age_s [pid]
ctl() { bash "$R/libexec/ctl.sh"; }
check() { if eval "$2"; then pass=$((pass + 1)); else failn=$((failn + 1)); echo "FAIL: $1"; fi; }
flag() { cat "$F/flag"; }
deadpid() { sleep 0 & local p=$!; wait $p; echo $p; }

reset; ctl
check "no sessions -> sleep" '[ $(flag) = 0 ] && [ -s $CARRY_ON_HOME/heartbeat ]'
reset; sess a busy 5; ctl
check "fresh busy with live pid -> awake" '[ $(flag) = 1 ] && [ $(cat $CARRY_ON_HOME/applied) = 1 ]'
reset; sess a idle 300; ctl
check "idle 5 min ago -> awake" '[ $(flag) = 1 ]'
reset; sess a idle 660; ctl
check "idle 11 min ago -> sleep" '[ $(flag) = 0 ]'
reset; sess a waiting 600; ctl
check "waiting 10 min -> awake" '[ $(flag) = 1 ]'
reset; sess a waiting 1900; ctl
check "waiting past 30 min cap -> sleep, marked expired" '[ $(flag) = 0 ] && grep -q ^expired $CARRY_ON_HOME/sessions/a'
reset; sess a busy 5 "$(deadpid)"; ctl
check "busy but claude died -> file removed, sleep" '[ $(flag) = 0 ] && [ ! -e $CARRY_ON_HOME/sessions/a ]'
reset; echo "busy $(( $(date +%s) - 3700 ))" > "$CARRY_ON_HOME/sessions/a"; ctl
check "busy without pid, 61 min old -> stale, sleep" '[ $(flag) = 0 ]'
reset; sess a busy 3700; ctl
check "busy 61 min, live pid, no CPU in children -> sleep" '[ $(flag) = 0 ]'
reset; sess a busy 5; battery 15; ctl
check "on battery under floor -> sleep" '[ $(flag) = 0 ]'
reset; sess a busy 5; battery 50; ctl
check "on battery above floor -> awake" '[ $(flag) = 1 ]'
reset; echo 'CHARGER_MODE=1' > "$CARRY_ON_CONFIG"; ctl
check "charger mode on AC -> awake with no session" '[ $(flag) = 1 ]'
reset; echo 1 > "$F/flag"; ctl
check "flag set by another app -> left alone, no sudo call" '[ $(flag) = 1 ] && [ ! -e $F/sudo_calls ]'
reset; echo 1 > "$CARRY_ON_HOME/applied"; sess a busy 5; ctl
check "flag cleared outside (boot) while busy -> set again" '[ $(flag) = 1 ]'
reset; sess a busy 5; echo 46 > "$F/btemp"; ctl
check "battery 46C -> auto pause, still awake" '[ "$(cat $CARRY_ON_HOME/cooldown)" = auto ] && [ $(flag) = 1 ]'
echo 30 > "$F/btemp"; ctl
check "cooled to 30C -> auto pause lifted" '[ ! -e $CARRY_ON_HOME/cooldown ]'
echo manual > "$CARRY_ON_HOME/cooldown"; ctl
check "manual pause survives cooling" '[ -e $CARRY_ON_HOME/cooldown ]'
reset; sess a busy 5; echo 44 > "$F/btemp"; echo Yes > "$F/lid"; ctl
check "44C counts as Hot with lid closed (offset 2)" '[ -e $CARRY_ON_HOME/cooldown ]'
reset; sess a busy 5; touch "$CARRY_ON_HOME/heat_ack"; echo 46 > "$F/btemp"; ctl
check "keepgoing suppresses auto pause" '[ ! -e $CARRY_ON_HOME/cooldown ]'
reset; sess a busy 5; echo 49 > "$F/btemp"; echo Yes > "$F/lid"; ctl
check "critical heat, lid closed -> flag off and sleepnow" '[ $(flag) = 0 ] && [ -e $F/slept ]'
reset; sess a busy 5; echo 3 > "$F/pressure"; ctl
check "thermal pressure trapping -> critical, flag off; lid open so no sleepnow" '[ $(flag) = 0 ] && [ ! -e $F/slept ]'
reset; sess a idle 1200; echo 30 > "$CARRY_ON_HOME/idle_minutes"; ctl
check "timer 30: idle 20 min ago -> awake" '[ $(flag) = 1 ]'
rm -f "$CARRY_ON_HOME/sessions/a"; ctl
check "timer override dropped when Mac goes back to sleep" '[ $(flag) = 0 ] && [ ! -e $CARRY_ON_HOME/idle_minutes ]'
reset; : > "$F/btemp"; sess a idle 1200; echo 30 > "$CARRY_ON_HOME/idle_minutes"; ctl
check "no battery sensor -> long timer ignored" '[ $(flag) = 0 ]'
reset; echo $(( $(date +%s) + 600 )) > "$CARRY_ON_HOME/force"; ctl
check "carry-on keep -> awake" '[ $(flag) = 1 ]'

# hook.sh
reset
echo '{"session_id":"s1"}' | bash "$R/libexec/hook.sh" busy
check "hook writes busy" 'grep -q "^busy [0-9]*" $CARRY_ON_HOME/sessions/s1'
echo '{"session_id":"s1"}' | bash "$R/libexec/hook.sh" idle
check "hook writes idle" 'grep -q "^idle" $CARRY_ON_HOME/sessions/s1'
echo "idle $(( $(date +%s) + 5 ))" > "$CARRY_ON_HOME/sessions/s1"
echo '{"session_id":"s1"}' | bash "$R/libexec/hook.sh" busy
check "late async busy does not overwrite newer idle" 'grep -q "^idle" $CARRY_ON_HOME/sessions/s1'
echo "waiting 100" > "$CARRY_ON_HOME/sessions/s1"
echo '{"session_id":"s1"}' | bash "$R/libexec/hook.sh" waiting
check "repeat waiting keeps first timestamp" 'grep -q "^waiting 100 " $CARRY_ON_HOME/sessions/s1'
echo '{"session_id":"s1"}' | bash "$R/libexec/hook.sh" end
check "hook end removes session" '[ ! -e $CARRY_ON_HOME/sessions/s1 ]'
echo '{"session_id":"../../evil"}' | bash "$R/libexec/hook.sh" busy
check "session id cannot escape sessions folder" '[ -e $CARRY_ON_HOME/sessions/evil ] && [ ! -e $W/evil ]'

# heat-gate.sh
reset
out=$(bash "$R/libexec/heat-gate.sh"); check "heat-gate passes when not paused" '[ -z "$out" ]'
echo auto > "$CARRY_ON_HOME/cooldown"; echo 'COOLDOWN_MAX_MIN=0' > "$CARRY_ON_CONFIG"
out=$(bash "$R/libexec/heat-gate.sh"); check "heat-gate denies after max wait" 'echo "$out" | jq -e ".hookSpecificOutput.permissionDecision == \"deny\"" >/dev/null'

# cmd.sh (SSH forced command)
for bad in "rm -rf /" "timer abc" "run ../x" "status; id" "keep 1 2"; do
  SSH_ORIGINAL_COMMAND="$bad" bash "$R/libexec/cmd.sh" >/dev/null 2>&1
  check "cmd.sh rejects '$bad'" '[ $? = 1 ]'
done
reset; SSH_ORIGINAL_COMMAND="timer 45" bash "$R/libexec/cmd.sh" >/dev/null
check "cmd.sh accepts 'timer 45'" '[ "$(cat $CARRY_ON_HOME/idle_minutes)" = 45 ]'

# watchdog.sh
wd() { CARRY_ON_TEST="$F/bin" CARRY_ON_RUN="$W/run" bash "$R/root/watchdog.sh" "$W/home"; }
mkdir -p "$W/run" "$W/home/.carry-on"; echo 1 > "$F/flag"; echo 0 > "$F/wake"; echo Nominal > "$F/pm"; echo No > "$F/lid"
wd; check "watchdog resets flag at boot" '[ $(flag) = 0 ] && [ -e $W/run/carry-on.booted ]'
echo 1 > "$F/flag"; touch "$W/home/.carry-on/heartbeat"; wd
check "watchdog leaves flag with fresh heartbeat" '[ $(flag) = 1 ]'
touch -t "$(date -v-5M +%Y%m%d%H%M)" "$W/home/.carry-on/heartbeat"; wd
check "watchdog clears flag on stale heartbeat" '[ $(flag) = 0 ]'
echo 1 > "$F/flag"; date +%s > "$F/wake"; wd
check "watchdog skips staleness right after wake" '[ $(flag) = 1 ]'
echo 0 > "$F/wake"; touch "$W/home/.carry-on/heartbeat"; echo Yes > "$F/lid"; echo Serious > "$F/pm"; rm -f "$F/slept"; wd
check "watchdog: Serious pressure with lid closed -> sleep" '[ $(flag) = 0 ] && [ -e $F/slept ]'

# inbox.sh (fake ntfy and tmux; signature built from the documented formula, not inbox_sig)
cat > "$F/bin/curl" <<'EOF2'
#!/bin/bash
for a in "$@"; do case "$a" in *json\?poll=1*) echo "$a" >> "$FAKE/polls"; cat "$FAKE/ntfy"; exit 0 ;; esac; done
cat > /dev/null
EOF2
cat > "$F/bin/tmux" <<'EOF2'
#!/bin/bash
case "$1" in
  ls) cat "$FAKE/tmux_ls" 2>/dev/null ;;
  new-session) echo "$4: ${*: -1}" >> "$FAKE/tmux_log"; echo "$4: 1 windows" >> "$FAKE/tmux_ls" ;;
  send-keys) [ "$4" = -l ] && echo "keys $3: $5" >> "$FAKE/tmux_log"; true ;;
  has-session) grep -q "^${3#=}:" "$FAKE/tmux_ls" 2>/dev/null ;;
  list-panes) cat "$FAKE/panes" 2>/dev/null ;;
esac
EOF2
chmod +x "$F/bin/curl" "$F/bin/tmux"
SECRET=$(printf 'k%.0s' {1..40}); mkdir -p "$W/proj"; echo "proj = $W/proj" > "$W/projects"
export CARRY_ON_PROJECTS="$W/projects" CO_TYPE_DELAY=0
iconf() { printf 'NTFY_IDEAS_TOPIC=ideas\nNTFY_CONTROL_TOPIC=ctl\nINBOX_SECRET=%s\n' "$SECRET" > "$CARRY_ON_CONFIG"; }
msg() {   # id topic age_s payload [nonce] [secret]; TS overrides the phone timestamp
  local ts=${TS:-$(date +%s)} n=${5:-n$RANDOM$RANDOM} sig
  sig=$(printf '%s\n%s\n%s\n%s\n%s\n%s' "${6:-$SECRET}" "$2" "$ts" "$n" "$4" "${6:-$SECRET}" | shasum -a 256 | cut -d' ' -f1)
  local p=$4; [ "${7:-}" = trim ] && p=${p%" "}
  jq -nc --arg id "$1" --arg t "$2" --argjson time $(($(date +%s) - $3)) --arg m "$(printf '%s %s %s\n%s' "$ts" "$n" "$sig" "$p")" \
    '{event: "message", id: $id, topic: $t, time: $time, message: $m}' >> "$F/ntfy"
}
inbox() { bash "$R/libexec/inbox.sh"; : > "$F/ntfy"; }
ireset() { reset; iconf; rm -f "$F/polls" "$F/tmux_log" "$F/tmux_ls"; : > "$F/ntfy"; }

ireset; inbox
check "inbox first poll asks only for new messages" 'grep -q "since=[0-9]\{10\}\$" $F/polls'
rm -f "$F/polls"; inbox
check "inbox remembers its start time before any message arrives" 'grep -q "^[0-9]\{10\}$" $CARRY_ON_HOME/inbox_last'

msg m1 ctl 5 "timer 45" nonce0001; inbox
check "signed control 'timer 45' runs" '[ "$(cat $CARRY_ON_HOME/idle_minutes)" = 45 ] && [ "$(cat $CARRY_ON_HOME/inbox_last)" = m1 ]'
rm -f "$CARRY_ON_HOME/idle_minutes"; msg m2 ctl 5 "timer 45" nonce0001; inbox
check "replayed nonce rejected" '[ ! -e $CARRY_ON_HOME/idle_minutes ]'
msg m3 ctl 5 "timer 45" "" wrongsecretwrongsecretwrongsecret00; inbox
check "wrong secret rejected" '[ ! -e $CARRY_ON_HOME/idle_minutes ]'
TS=$(date +%Y%m%d%H%M%S) msg m4a ctl 5 "timer 46"; inbox
check "Shortcuts-style yyyyMMddHHmmss timestamp accepted" '[ "$(cat $CARRY_ON_HOME/idle_minutes)" = 46 ]'
rm -f "$CARRY_ON_HOME/idle_minutes"; TS=20200101000000 msg m4b ctl 5 "timer 46"; inbox
check "old yyyyMMddHHmmss timestamp rejected" '[ ! -e $CARRY_ON_HOME/idle_minutes ]'
msg m4 ctl 1200 "timer 45"; inbox
check "control 20 min old dropped" '[ ! -e $CARRY_ON_HOME/idle_minutes ]'
msg m5 ideas 5 "proj
fix the
tests"; inbox
check "idea starts idea-1 in tmux with prompt on one line" 'grep -q "idea-1: claude --remote-control .Idea 1." $F/tmux_log && grep -q "keys idea-1: fix the tests" $F/tmux_log'
msg m6 ideas 7200 "proj
second idea"; inbox
check "idea 2 h old accepted but queued while idea-1 runs" '[ "$(ls $CARRY_ON_HOME/queue | wc -l)" -eq 1 ]'
: > "$F/tmux_ls"; inbox
check "queued idea starts once idea-1 is gone" 'grep -q "keys idea-2: second idea" $F/tmux_log && [ -z "$(ls $CARRY_ON_HOME/queue)" ]'
ireset; battery 30; msg m7 ideas 5 "proj
on battery"; inbox
check "idea on battery at 30% is queued, not started" '[ ! -e $F/tmux_log ] && [ "$(ls $CARRY_ON_HOME/queue | wc -l)" -eq 1 ]'
ireset; msg m8 ideas 5 "../etc
evil"; inbox
check "idea with bad project name rejected" '[ -z "$(ls $CARRY_ON_HOME/queue)" ] && [ ! -e $F/tmux_log ]'
check "project names match regardless of case" '[ "$(CARRY_ON_PROJECTS=$W/projects bash -c ". $R/libexec/common.sh; project_dir Proj")" = "$W/proj" ]'
ireset; msg m10 ideas 5 "Proj
fix it " "" "" trim; inbox
check "idea signed with a trailing space ntfy trimmed is accepted" 'grep -q "keys idea-1: fix it" $F/tmux_log'
ireset; msg m11 ideas 5 "nosuch
do it"; inbox
check "idea for an unknown project rejected, not queued" '[ -z "$(ls $CARRY_ON_HOME/queue)" ] && [ ! -e $F/tmux_log ]'
ireset; msg m9 ctl 5 "run ../../x"; inbox
check "signed but disallowed control does nothing" '[ ! -e $F/tmux_log ]'
reset; printf 'NTFY_IDEAS_TOPIC=ideas\nNTFY_CONTROL_TOPIC=ctl\nINBOX_SECRET=short\n' > "$CARRY_ON_CONFIG"; rm -f "$F/polls"; inbox
check "inbox stays off with a short secret" '[ ! -e $F/polls ]'

# --- usage limits and auto-continue ---
lim() { echo "$1 $(( $(date +%s) - $2 )) $$ ${3:--} $W/proj" > "$CARRY_ON_HOME/sessions/L1"; }   # state age reset
lstate() { cut -d' ' -f1 "$CARRY_ON_HOME/sessions/L1"; }
ireset; rm -f "$F/panes"
echo '{"session_id":"L1","cwd":"/tmp/a b","error":"rate_limit","error_details":"429, resets at 1897000000"}' | bash "$R/libexec/hook.sh" limit
check "limit hook stores reset time and a cwd with spaces" 'grep -q "^limit [0-9]* [-0-9]* 1897000000 /tmp/a b$" $CARRY_ON_HOME/sessions/L1'
echo '{"session_id":"L1"}' | bash "$R/libexec/hook.sh" resumed
check "quota_auto_resume_fired marks the session busy" '[ "$(lstate)" = busy ]'
ireset; lim limit 60 $(( $(date +%s) + 3600 )); ctl
check "limit, reset in 1 h, on charger -> awake" '[ $(flag) = 1 ]'
ireset; battery 80; lim limit 60 $(( $(date +%s) + 3600 )); ctl
check "limit on battery -> sleep, one alert" '[ $(flag) = 0 ] && ls $CARRY_ON_HOME/alerts | grep -q "^once-limit-L1"'
ireset; lim limit 60 $(( $(date +%s) + 3 * 86400 )); ctl
check "weekly limit -> alert only, no awake" '[ $(flag) = 0 ] && [ "$(lstate)" = limit-off ]'
ireset; lim limit 60; ctl
check "limit with unknown reset, on charger -> awake (5 h window)" '[ $(flag) = 1 ]'
ireset; lim limit 4000 $(( $(date +%s) - 300 )); ctl
check "reset passed, project not in AUTO_CONTINUE -> alert, limit-off" '[ "$(lstate)" = limit-off ] && [ ! -e $F/tmux_log ]'
ireset; echo "AUTO_CONTINUE_PROJECTS=proj" >> "$CARRY_ON_CONFIG"; echo "$$ co-proj:0.0" > "$F/panes"
lim limit 4000 $(( $(date +%s) - 300 )); ctl
check "reset passed in an auto-continue tmux session -> types please continue" 'grep -q "keys co-proj:0.0: please continue" $F/tmux_log && [ "$(lstate)" = busy ]'
lim limit 4000 $(( $(date +%s) - 300 )); ctl
check "auto-continue at most once a day" '[ "$(grep -c "please continue" $F/tmux_log)" = 1 ] && [ "$(lstate)" = limit-off ]'
ireset; echo "AUTO_CONTINUE_PROJECTS=proj" >> "$CARRY_ON_CONFIG"; echo "$$ co-proj:0.0" > "$F/panes"; lim stale 10; ctl
check "quota stale in auto-continue session -> types please continue" 'grep -q "please continue" $F/tmux_log'
ireset; lim stale 10; ctl
check "quota stale elsewhere -> alert only" '[ "$(lstate)" = limit-off ] && [ ! -e $F/tmux_log ]'

# --- Remote Control ---
export HOME="$W/home"; mkdir -p "$HOME/.claude"; echo '{"theme":"dark"}' > "$HOME/.claude/settings.json"
ireset; bash "$R/bin/carry-on" rc on >/dev/null
check "rc on sets remoteControlAtStartup" '[ "$(jq .remoteControlAtStartup $HOME/.claude/settings.json)" = true ]'
bash "$R/bin/carry-on" rc off >/dev/null
check "rc off restores settings exactly" '[ "$(jq -c . $HOME/.claude/settings.json)" = "{\"theme\":\"dark\"}" ]'
echo '{"remoteControlAtStartup":false}' > "$HOME/.claude/settings.json"; bash "$R/bin/carry-on" rc on >/dev/null; bash "$R/bin/carry-on" rc off >/dev/null
check "rc off puts back an earlier false" '[ "$(jq .remoteControlAtStartup $HOME/.claude/settings.json)" = false ]'
ireset; echo "RC_PROJECTS='proj nope'" >> "$CARRY_ON_CONFIG"; bash "$R/bin/carry-on" rc ensure
check "rc ensure starts a server for listed projects only" 'grep -q "^rc-proj: claude remote-control --continue || claude remote-control --name .proj. --spawn same-dir" $F/tmux_log && ! grep -q nope $F/tmux_log'
rm -f "$CARRY_ON_HOME/rc/proj"; bash "$R/bin/carry-on" rc ensure
check "rc ensure leaves a running server alone" '[ "$(grep -c "^rc-proj" $F/tmux_log)" = 1 ]'
: > "$F/tmux_ls"; bash "$R/bin/carry-on" rc ensure
check "rc ensure restarts a server that stopped" '[ "$(grep -c "^rc-proj" $F/tmux_log)" = 2 ]'
: > "$F/tmux_ls"; bash "$R/bin/carry-on" rc ensure
check "rc ensure backs off 5 min if it stops again at once" '[ "$(grep -c "^rc-proj" $F/tmux_log)" = 2 ]'

# --- cloud branches ---
G="$W/git"; mkdir -p "$G"
git init -q --bare "$G/origin.git"
git -C "$G" clone -q origin.git seed 2>/dev/null; git -C "$G/seed" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$G/seed" push -q origin HEAD:main HEAD:claude/one 2>/dev/null
git -C "$G" clone -q origin.git work 2>/dev/null; echo "work = $G/work" >> "$W/projects"
ireset; bash "$R/bin/carry-on" cloud check
check "cloud check records existing branches without alerting" 'grep -qx claude/one $CARRY_ON_HOME/cloud/work && ! grep -qx main $CARRY_ON_HOME/cloud/work'
git -C "$G/seed" push -q origin HEAD:claude/two 2>/dev/null; bash "$R/bin/carry-on" cloud check
check "cloud check sees a new cloud branch" 'grep -qx claude/two $CARRY_ON_HOME/cloud/work'
bash "$R/bin/carry-on" cloud get work claude/two >/dev/null 2>&1
check "cloud get makes a separate worktree" '[ -d "$G/work-claude-two" ] && [ "$(git -C $G/work-claude-two branch --show-current)" = claude/two ]'
bash "$R/bin/carry-on" cloud get work "../../evil" >/dev/null 2>&1
check "cloud get refuses a bad branch name" '[ $? = 1 ]'

# --- hotspot fallback ---
printf '#!/bin/bash\nexit 1\n' > "$F/bin/ping"; printf '#!/bin/bash\necho "$*" >> "$FAKE/net"\n' > "$F/bin/networksetup"
printf '#!/bin/bash\necho hunter2\n' > "$F/bin/security"; chmod +x "$F/bin/ping" "$F/bin/networksetup" "$F/bin/security"
ireset; rm -f "$F/net"; echo "HOTSPOT_SSID='My Phone'" >> "$CARRY_ON_CONFIG"; sess a busy 5; ctl
check "offline under 60 s -> no join yet" '! grep -q setairportnetwork $F/net 2>/dev/null'
touch -t "$(date -v-2M +%Y%m%d%H%M)" "$CARRY_ON_HOME/offline_since"; ctl
check "offline 60 s while busy -> joins the hotspot" 'grep -q "setairportnetwork en0 My Phone hunter2" $F/net'
rm -f "$F/bin/ping" "$F/bin/networksetup" "$F/bin/security"

# --- hard pause ---
ireset; echo HARD_PAUSE=1 >> "$CARRY_ON_CONFIG"
bash -c 'yes > /dev/null & wait' & ROOT=$!; sleep 2; HOT=$(pgrep -P $ROOT yes)
echo "busy $(date +%s) $ROOT" > "$CARRY_ON_HOME/sessions/h"; echo manual > "$CARRY_ON_HOME/cooldown"; ctl
check "hard pause stops the busy child, not its claude" '[ "$(ps -o state= -p $HOT | cut -c1)" = T ] && [ "$(ps -o state= -p $ROOT | cut -c1)" != T ]'
bash "$R/bin/carry-on" resume >/dev/null
check "resume sends SIGCONT" '[ "$(ps -o state= -p $HOT | cut -c1)" != T ] && [ ! -e $CARRY_ON_HOME/stopped ]'
kill $HOT $ROOT 2>/dev/null; wait $ROOT 2>/dev/null

echo "$pass passed, $failn failed"
[ "$failn" = 0 ]
