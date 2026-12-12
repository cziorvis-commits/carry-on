# Carry-on

Close the lid and carry on: run and steer Claude Code from your phone.

**Carry-on keeps a MacBook awake with the lid closed only while Claude Code is working, then lets it sleep again on its own.**
You follow the session, approve permission prompts and start new tasks from your iPhone through Claude Code's Remote Control.
It needs no external display, no paid app and no open ports. It is plain shell scripts you can read in 10 minutes, plus one launchd agent, one root watchdog and Claude Code hooks.

- Lid-closed keep-awake that turns itself off when Claude goes idle, even on battery (`pmset disablesleep`, which works where `caffeinate` doesn't once the lid is shut)
- A root watchdog that always restores sleep: at boot, when the controller dies, and on serious thermal pressure
- Heat and battery cut-offs: battery-temperature alerts, auto-pause of Claude's tool calls when hot, forced sleep when critical
- Remote Control switched on for every local Claude Code session, plus always-on `claude remote-control` servers
- An iPhone idea inbox and Shortcuts buttons over ntfy or SSH, with signed messages
- Auto-continue after Claude usage limits, and alerts for branches from Claude Code on the web

Not affiliated with Anthropic. Apple Silicon, macOS 13 or later, Claude Code 2.1.51 or later. MIT licensed.

## FAQ

**How do I keep my MacBook awake with the lid closed while Claude Code runs?**
Install Carry-on. Claude Code hooks report when a session is busy, waiting for your approval or idle. A controller turns lid-closed sleep off only during that time, and for 10 minutes after the last session goes idle.

**Why not just use `caffeinate` or Amphetamine?**
`caffeinate` only blocks idle sleep, so a MacBook still sleeps when you shut the lid without an external display. General keep-awake apps don't know when Claude Code has finished. They either sleep mid-task or keep a closed Mac awake in your bag. Carry-on follows Claude's actual state and always falls back to normal sleep.

**Can I approve Claude Code prompts from my phone?**
Yes. Carry-on turns on Claude Code's Remote Control for every session. Open the Claude app, tap Code, then pick the session to approve prompts and send follow-ups. The Mac stays awake while a prompt waits for you, for up to 30 minutes.

**Is it safe to leave a closed MacBook running?**
Every failure path ends in normal sleep. The watchdog restores sleep at boot, when the controller stops, and on serious thermal pressure. Battery temperature, low charge and an approval left unanswered too long all release it. Keep the Mac on a hard surface, not in a bag.

**How is it different from Lidnight, ClamDown or Sleepless?**
Those focus on keeping the Mac awake. Carry-on focuses on the phone workflow for Claude Code: an idea inbox, Shortcuts buttons with nothing extra to install, a heat pause that holds Claude's tool calls, and auto-continue after usage limits. Everything is readable shell scripts.

## How it works

| Part | Runs as | Job |
|---|---|---|
| `libexec/hook.sh` | you, from Claude Code hooks | writes `~/.carry-on/sessions/<id>`: `busy`, `waiting`, `idle` or a usage-limit state, with a timestamp, claude's PID and the folder |
| `libexec/ctl.sh` | you, launchd agent every 30 s | decides, sets `pmset -a disablesleep 1/0` through a sudo rule for exactly those two commands, writes a heartbeat; also handles usage limits, hard pause, the hotspot fallback, Remote Control servers and the cloud-branch check |
| `libexec/heat-gate.sh` | you, synchronous PreToolUse hook | holds tool calls while `~/.carry-on/cooldown` exists, denies them after 10 min |
| `root/watchdog.sh` | root, at boot and every 60 s, root-owned in `/usr/local/libexec/carry-on` | clears the flag at boot, when the heartbeat is over 90 s old, and on Serious thermal pressure with the lid shut |
| `libexec/inbox.sh` | you, launchd agent every 10 s | idea inbox and phone control over ntfy, signed messages only |
| `bin/carry-on` | you | `status`, `timer`, `keep`, `off`, `pause`, `resume`, `keepgoing`, `sleep`, `run`, `rc`, `cloud`, `send`, `doctor` |

The Mac stays awake while a session is busy, or waiting for your approval (for up to 30 min), and for 10 min after the last one goes idle.
Battery under 20%, critical heat or any doubt means normal sleep.
A session whose claude process is gone is dropped. A busy session with no hook activity for an hour is kept only while claude's child processes use CPU (a long build), for 8 hours at most.

Heat: battery temperature is the main sensor (`ioreg`, no root), with macOS thermal pressure as a backstop and macmon CPU temperature as an option.
Warm sends an alert, Hot pauses Claude's tool calls until the Mac is back under Normal, and Critical forces sleep. Limits are 2 °C stricter with the lid closed.
If no battery sensor can be read, Carry-on treats the heat as Warm and ignores long idle timers.

## Install

```sh
./install.sh --dry-run   # lists every system change
./install.sh             # asks for sudo for the sudoers rule and the watchdog
carry-on doctor --live
```

Then go to System Settings › Lock Screen and require a password immediately after the display turns off, because the Mac now stays logged in with the lid shut.
Keep Low Power Mode on for battery, and leave the Mac on a hard surface, not in a bag.

Settings: `~/.config/carry-on/config` (every default is documented in `config.example`). Log: `~/Library/Logs/carry-on.log`.

Uninstall: `./uninstall.sh` (also takes `--dry-run`). It removes the jobs, the sudoers rule, the root files, `~/.carry-on`, the config and the hook entries.

## Phone

1. **Remote Control** (approvals and follow-ups): turned on for every local session automatically (see below). On the phone, open the Claude app, tap Code, then pick the session; online sessions show a green dot.
2. **Alerts**: set `NTFY_TOPIC` (a long random name) and `NTFY_TOKEN` in the config and subscribe in the ntfy app. Alerts say "needs you", "done", heat and battery, and contain no prompts or file names. With `ALERTS=closed` (the default), "needs you" and "done" are only sent while the lid is shut.
3. **Shortcuts buttons over SSH**: turn on System Settings › General › Sharing › Remote Login, turn password logins off, and add the phone's key to `~/.ssh/authorized_keys` locked to one command:
   ```
   restrict,command="/Users/YOU/.carry-on/libexec/cmd.sh" ssh-ed25519 AAAA... phone
   ```
   In Shortcuts, use "Run Script Over SSH" with `status`, `pause`, `resume`, `timer 45`, `keep 120`, `keepgoing`, `sleep` or `run <project>`. Anything else is refused.
4. **Idea inbox and buttons from anywhere** (over ntfy, no SSH needed): see below.
5. **Hotspot**: join your iPhone hotspot once and set Wi-Fi "Ask to join hotspots" to Automatic. Remote Control only needs internet. As a fallback, set `HOTSPOT_SSID` and store the password with `security add-generic-password -s carry-on-hotspot -a "<name>" -w`. If work is running and the internet has been gone for 60 s, Carry-on joins that network.

### Remote Control, switched on automatically

- **Every local session.** `install.sh` runs `carry-on rc on`, which sets `remoteControlAtStartup: true` in `~/.claude/settings.json`. That is Claude Code's own "Enable Remote Control for all sessions" setting, so every `claude` you start on this Mac shows up in the Claude app with no flag needed. `carry-on rc off` puts back exactly what was there before, and so does uninstall.
- **Always-on servers.** List projects in `RC_PROJECTS` and Carry-on keeps `claude remote-control` running for each one in tmux session `rc-<name>`. You can then start new sessions in that folder from your phone even when nothing is running on the Mac. Phone-started sessions get their own git worktree by default (`RC_SPAWN=worktree`), so they never touch your uncommitted work. If a server stops, it is restarted with `--continue` to reattach, with a 5-minute backoff. To stop one for good, remove it from `RC_PROJECTS`. A folder must be trusted first, so run `claude` in it once.
- `carry-on run <project> [prompt]` still starts a single named session in tmux.

### Usage limits

When a session stops on a usage limit, the `StopFailure` hook (matcher `rate_limit`) marks it.
- **Mac awake:** while the limit is on, the Mac stays awake only on the charger and only if the reset is under 5 hours away (`LIMIT_AWAKE_H`). Otherwise it may sleep, and you get "Limit hit, resets at …".
- **Claude Code's own auto-resume:** the `quota_auto_resume_fired`, `quota_auto_resume_stale` and `quota_auto_resume_disabled` notifications report whether it resumed, needs Enter because the reset passed during sleep, or gave up.
- **Fallback:** if Claude didn't resume, Carry-on types `please continue` into the session for projects in `AUTO_CONTINUE_PROJECTS` that run in tmux, at most once a day. Everything else gets an alert, so you can continue from the Claude app.
- **Weekly limits** (reset more than 24 h away) only alert, so nothing runs unattended days later.

### Cloud fallback when the Mac is asleep

If the Status button gets no reply, start the task in Claude Code on the web from the Claude app instead. It runs in Anthropic's cloud on its own branch, needs a GitHub repo, and can't use your local-only files.
With `CLOUD_WATCH=1`, the Mac runs `git fetch` on each listed project every 30 min while awake and alerts you about new `claude/…` branches.
- `carry-on cloud` lists them.
- `carry-on cloud get <project> <branch>` checks one out into a separate worktree, next to the project, without touching your working copy.
- `claude --teleport` pulls the cloud session itself onto the Mac.

Never auto-merge: review the branch first.

### Idea inbox

Send a task from your phone, and the Mac starts a Claude Code session on it the next time it is awake and safe. You then follow along in the Claude app.

1. In `~/.config/carry-on/config`, set `NTFY_IDEAS_TOPIC` and `NTFY_CONTROL_TOPIC` (two long random names), plus `INBOX_SECRET` (`openssl rand -hex 32`). List allowed folders in `~/.config/carry-on/projects`.
2. `local.carry-on.inbox` checks both topics every 10 s while the Mac is awake. It picks up messages sent while the Mac slept, if ntfy still holds them (12 h on ntfy.sh).
3. An idea starts only if the Mac is on the charger or above 50%, heat is Normal, nothing is paused and no other `idea-*` session is running. Otherwise it waits in `~/.carry-on/queue/`. It runs `claude --remote-control "Idea N"` in tmux session `idea-N` in normal permission mode, so anything risky still asks you. Exit the session to free the slot.
4. Control commands are the same as the SSH ones: `status`, `pause`, `resume`, `timer 45`, `keep 120`, `off`, `keepgoing`, `sleep`, `run <project>`. Replies go to `NTFY_TOPIC`, so subscribe to it in the ntfy app.
5. Test from the Mac: `carry-on send control status`, or `carry-on send ideas "$(printf 'myproject\nfix the flaky test')"`.

**macOS folder access.** A tmux started by a background job can't open folders in Documents, and macOS shows no prompt, so sessions there hang. The installer adds `Carry-on tmux.app`, which starts tmux at login. Allow it once in System Settings › Privacy & Security › Files & Folders (Documents Folder), or add it under Full Disk Access.

**Message format.** The first line is `<time> <nonce> <signature>`, where time is Unix seconds or `yyyyMMddHHmmss` local time (Shortcuts can't make Unix time), and the rest is the payload. For ideas, the payload is the project name, then the prompt on the following lines. For control, it is one command.
The signature is the SHA-256 hex of these six lines joined by newlines: the secret, the topic name, the time exactly as sent, the nonce, the payload, then the secret again. There is no trailing newline.
The Mac ignores anything unsigned, older than 10 min (control) or 24 h (ideas) by ntfy's clock, or with a nonce it has already seen.

**Phone Shortcuts, ready-made.** Run `shortcuts/make-shortcuts.sh` on the Mac. It writes signed Status, Pause, Resume, Keep Awake, Sleep and Idea Shortcuts, built from your config, to `~/.carry-on/shortcuts/`. They contain your secret, so they never go in the repo. Open each one to add it; iCloud syncs them to the iPhone. The first run asks to connect to ntfy.sh: choose Always Allow. Put them on the Home Screen or ask Siri.

To build one by hand: Text with Current Date formatted as `yyyyMMddHHmmss`; Random Number 10000000–99999999; Text with the six signing lines, then Generate Hash SHA256 on that Text; Text `time nonce hash`, a new line, the payload; Get Contents of URL, POST `https://ntfy.sh/<topic>`, Request Body File set to that Text.

**Privacy.** Idea prompts pass through the ntfy server, and on ntfy.sh any topic that isn't reserved can be read by anyone who knows its name. Use long random names, reserve the topics with a token, or self-host ntfy. Replies and alerts contain only states and numbers.

## Safety checks before you trust it

- [ ] `launchctl bootout gui/$(id -u)/local.carry-on.ctl` during a session: the flag clears within about 90 s.
- [ ] Reboot with the flag set: `pmset -g | grep SleepDisabled` shows nothing or 0 afterwards.
- [ ] On battery at 21% with a session busy: the Mac sleeps once the charge drops under 20%.
- [ ] Close the lid during a long task, approve from the phone: the Mac sleeps about 10 min after the task ends.
- [ ] Open the lid: it asks for your password.

`tests/test.sh` covers the controller's decisions, the hooks, heat-gate, the SSH command filter, the inbox (signatures, replays, staleness, queueing), usage limits and auto-continue, Remote Control setup, cloud branches, the hotspot fallback, hard pause and the watchdog, using fake `pmset` and fake sensors.

## Notes

- Changes from the plan: the flag is set whether the lid is open or closed. The plan used `caffeinate` while the lid is open, but macOS sleeps the moment the lid shuts, before a 30 s controller could react, so the flag has to be set already. With the flag set, `caffeinate` adds nothing.
- Lid-closed behaviour depends on hardware and macOS version. `doctor --live` checks that the flag takes; do the ping test once.
- Other keep-awake apps (Lidnight, Amphetamine, ClamDown and similar) share the same flag. If something else set it, Carry-on leaves it alone and warns you.
- Hard pause (`HARD_PAUSE=1`): pausing also SIGSTOPs the busy tool processes under claude (child process trees using 5% CPU or more), so a running build stops heating too. claude itself keeps running. Resume, cooling down and uninstall all send SIGCONT.
- `carry-on run` from an SSH session may not reach claude's login in the Keychain. If that happens, start sessions from the Mac or from the Claude app.

## Left out

Token and cost tracking, which the plan leaves out for now. Fan control, which needs a root helper (see ClamDown) if heat keeps triggering pauses.
Alert action buttons were left out on purpose: they would put the ntfy token inside alert messages.

