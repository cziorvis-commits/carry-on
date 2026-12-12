#!/bin/bash
# Install Carry-on for the current user. ./install.sh --dry-run lists every change first.
set -euo pipefail
cd "$(dirname "$0")"
DRY=0; [ "${1:-}" = --dry-run ] && DRY=1
U=$(id -un); CO="$HOME/.carry-on"; CFG="$HOME/.config/carry-on"
ROOTDIR=/usr/local/libexec/carry-on
DAEMON=/Library/LaunchDaemons/local.carry-on.watchdog.plist
SETTINGS="$HOME/.claude/settings.json"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

step() { echo "+ $*"; [ "$DRY" = 1 ] || "$@"; }
# No terminal (e.g. started from an app or Claude Code's ! prompt): ask for the password in a macOS dialog.
SUDO=(sudo)
if ! [ -t 0 ] && [ -z "${SUDO_ASKPASS:-}" ]; then
  export SUDO_ASKPASS="$TMP/askpass"
  cat > "$SUDO_ASKPASS" <<'AP'
#!/bin/sh
exec osascript -e 'text returned of (display dialog "Carry-on needs your password to change system settings (sudo rule, watchdog)." default answer "" with hidden answer with title "Carry-on" with icon caution)'
AP
  chmod 700 "$SUDO_ASKPASS"; SUDO=(sudo -A)
fi
die() { echo "install: $*" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || die "macOS only"
[ "${EUID:-$(id -u)}" != 0 ] || die "run as yourself, not root; it asks for sudo when needed"
command -v jq >/dev/null || die "needs jq (brew install jq)"
# A root daemon must not run from anywhere you can write to, including parent folders.
for d in /usr/local /usr/local/libexec; do
  [ -d "$d" ] || continue
  [ "$(stat -f %u "$d")" = 0 ] && [ -z "$(find "$d" -maxdepth 0 -perm -022)" ] \
    || die "$d is not root-owned or is group/world writable; fix that first (the watchdog runs as root from below it)"
done

echo "== user files"
step mkdir -p "$CO/sessions" "$CO/bin" "$CO/libexec" "$CFG" "$HOME/Library/LaunchAgents" "$HOME/.local/bin"
step install -m 755 bin/carry-on "$CO/bin/carry-on"
step install -m 755 libexec/*.sh "$CO/libexec/"
step install -m 755 swiftbar/carry-on.30s.sh "$CO/swiftbar.30s.sh"
step ln -sf "$CO/bin/carry-on" "$HOME/.local/bin/carry-on"
[ -f "$CFG/config" ] || step cp config.example "$CFG/config"
[ -f "$CFG/projects" ] || step cp projects.example "$CFG/projects"
step chmod 600 "$CFG/config"   # it can hold the inbox secret

echo "== sudoers rule (exactly two commands, checked with visudo first)"
echo "$U ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0" > "$TMP/sudoers"
cat "$TMP/sudoers"
/usr/sbin/visudo -cf "$TMP/sudoers" || die "sudoers rule failed visudo check"
step "${SUDO[@]}" install -m 440 -o root -g wheel "$TMP/sudoers" /etc/sudoers.d/carry-on

echo "== root watchdog (root:wheel, outside your home folder)"
sed "s|__HOME__|$HOME|g" launchd/local.carry-on.watchdog.plist > "$TMP/watchdog.plist"
step "${SUDO[@]}" install -d -m 755 -o root -g wheel "$ROOTDIR"
step "${SUDO[@]}" install -m 755 -o root -g wheel root/watchdog.sh "$ROOTDIR/watchdog.sh"
step "${SUDO[@]}" launchctl bootout system "$DAEMON" 2>/dev/null || true
step "${SUDO[@]}" install -m 644 -o root -g wheel "$TMP/watchdog.plist" "$DAEMON"
step "${SUDO[@]}" touch /var/run/carry-on.booted   # this is an install, not a boot
step "${SUDO[@]}" launchctl bootstrap system "$DAEMON"

echo "== Carry-on tmux.app: starts tmux at login with Documents access (macOS asks once)"
step rm -rf "$CO/Carry-on tmux.app"
step osacompile -o "$CO/Carry-on tmux.app" -e 'do shell script quoted form of (POSIX path of (path to home folder) & ".carry-on/libexec/tmux-server.sh")'

echo "== controller agent (every 30 s), inbox agent (every 10 s, idle until configured), tmux at login"
for job in ctl inbox tmux; do
  dest="$HOME/Library/LaunchAgents/local.carry-on.$job.plist"
  sed "s|__HOME__|$HOME|g" "launchd/local.carry-on.$job.plist" > "$TMP/$job.plist"
  step launchctl bootout "gui/$(id -u)" "$dest" 2>/dev/null || true
  step install -m 644 "$TMP/$job.plist" "$dest"
  step launchctl bootstrap "gui/$(id -u)" "$dest"
done

echo "== Claude Code hooks in $SETTINGS (backup kept next to it)"
L="$CO/libexec"
jq -n --arg l "$L" '{
  UserPromptSubmit: [{hooks: [{type: "command", command: "\($l)/hook.sh busy", async: true}]}],
  PreToolUse: [{hooks: [{type: "command", command: "\($l)/hook.sh busy", async: true},
                        {type: "command", command: "\($l)/heat-gate.sh", timeout: 660}]}],
  PostToolUse: [{hooks: [{type: "command", command: "\($l)/hook.sh busy", async: true}]}],
  Notification: [
    {matcher: "permission_prompt", hooks: [{type: "command", command: "\($l)/hook.sh waiting", async: true}]},
    {matcher: "quota_auto_resume_fired", hooks: [{type: "command", command: "\($l)/hook.sh resumed", async: true}]},
    {matcher: "quota_auto_resume_stale", hooks: [{type: "command", command: "\($l)/hook.sh stale", async: true}]},
    {matcher: "quota_auto_resume_disabled", hooks: [{type: "command", command: "\($l)/hook.sh limit-off", async: true}]}],
  Stop: [{hooks: [{type: "command", command: "\($l)/hook.sh idle", async: true}]}],
  StopFailure: [{matcher: "rate_limit", hooks: [{type: "command", command: "\($l)/hook.sh limit", async: true}]}],
  SessionEnd: [{hooks: [{type: "command", command: "\($l)/hook.sh end"}]}]
}' > "$TMP/hooks.json"
[ -f "$SETTINGS" ] || echo '{}' > "$TMP/settings.json"
[ -f "$SETTINGS" ] && cp "$SETTINGS" "$TMP/settings.json"
# Drop any earlier Carry-on entries, then add the current ones.
jq --slurpfile add "$TMP/hooks.json" '
  .hooks = ((.hooks // {}) | with_entries(.value |= map(select(all(.hooks[]?; (.command // "") | contains("/.carry-on/libexec/") | not))))
            | with_entries(select(.value | length > 0)))
  | reduce ($add[0] | to_entries[]) as $e (.; .hooks[$e.key] += $e.value)' "$TMP/settings.json" > "$TMP/settings.new"
if [ "$DRY" = 1 ]; then
  echo "+ would merge these hooks:"; cat "$TMP/hooks.json"
else
  mkdir -p "$(dirname "$SETTINGS")"
  [ -f "$SETTINGS" ] && cp "$SETTINGS" "$SETTINGS.carry-on.bak"
  mv "$TMP/settings.new" "$SETTINGS"; echo "+ hooks merged"
fi

echo "== Remote Control for every local session (remoteControlAtStartup in $SETTINGS; carry-on rc off restores)"
step "$CO/bin/carry-on" rc on

others=$(pgrep -ilf 'lidnight|amphetamine|clamdown|sleepless|lidwork|lidawake|mac mini mode' || true)
[ -z "$others" ] || echo "WARNING: another keep-awake app is running and shares the same flag:
$others"

cat <<EOF

Done$( [ "$DRY" = 1 ] && echo " (dry run, nothing changed)" ).
Next:
  1. Make sure ~/.local/bin is on your PATH, then run: carry-on doctor --live
  2. System Settings > Lock Screen: require password immediately after the display turns off.
  3. Optional: brew install macmon tmux swiftbar; link $CO/swiftbar.30s.sh into SwiftBar's plugin folder.
  4. Phone alerts and idea inbox: fill in the ntfy settings in $CFG/config, list projects in
     $CFG/projects, then follow "Phone" in README.md.
EOF
