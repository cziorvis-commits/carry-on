#!/bin/bash
# Remove every file, rule, hook and launchd job Carry-on installed. --dry-run lists them.
set -uo pipefail
DRY=0; [ "${1:-}" = --dry-run ] && DRY=1
SETTINGS="$HOME/.claude/settings.json"
step() { echo "+ $*"; [ "$DRY" = 1 ] || "$@"; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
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

if [ -x "$HOME/.carry-on/bin/carry-on" ]; then
  step "$HOME/.carry-on/bin/carry-on" resume   # SIGCONT anything a hard pause stopped
  step "$HOME/.carry-on/bin/carry-on" rc off   # put remoteControlAtStartup back as it was
fi
step "${SUDO[@]}" /usr/bin/pmset -a disablesleep 0
step launchctl bootout "gui/$(id -u)/local.carry-on.ctl"
step launchctl bootout "gui/$(id -u)/local.carry-on.inbox"
step launchctl bootout "gui/$(id -u)/local.carry-on.tmux"
step "${SUDO[@]}" launchctl bootout system/local.carry-on.watchdog
step rm -f "$HOME/Library/LaunchAgents/local.carry-on.ctl.plist" "$HOME/Library/LaunchAgents/local.carry-on.inbox.plist" "$HOME/Library/LaunchAgents/local.carry-on.tmux.plist"
step "${SUDO[@]}" rm -f /Library/LaunchDaemons/local.carry-on.watchdog.plist /etc/sudoers.d/carry-on /var/run/carry-on.booted
step "${SUDO[@]}" rm -rf /usr/local/libexec/carry-on
step rm -rf "$HOME/.carry-on" "$HOME/.config/carry-on"
step rm -f "$HOME/.local/bin/carry-on" "$HOME/Library/Logs/carry-on.log" "$HOME/Library/Logs/carry-on.log.1" "$HOME/Library/Logs/carry-on.err.log" "$HOME/Library/Logs/carry-on.inbox.err.log"
if [ -f "$SETTINGS" ]; then
  echo "+ remove Carry-on hooks from $SETTINGS"
  if [ "$DRY" = 0 ]; then
    tmp=$(mktemp)
    jq 'if .hooks then .hooks |= (
          with_entries(.value |= map(select(all(.hooks[]?; (.command // "") | contains("/.carry-on/libexec/") | not))))
          | with_entries(select(.value | length > 0))) else . end' "$SETTINGS" > "$tmp" && mv "$tmp" "$SETTINGS"
    rm -f "$SETTINGS.carry-on.bak"
  fi
fi
echo "Carry-on removed. Still yours to delete: SwiftBar plugin links, tmux sessions (rc-*, idea-*),"
echo "cloud-branch worktrees, and the Keychain item carry-on-hotspot if you made one."
