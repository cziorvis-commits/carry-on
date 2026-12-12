# Security

## Threat model

- **Stuck awake.** The main risk is a closed Mac kept awake in a bag. Every failure path ends in `pmset -a disablesleep 0`: the root watchdog clears the flag at boot, when the controller's heartbeat is over 90 s old, and on Serious thermal pressure with the lid shut. Waiting for approval is capped at 30 min, busy sessions at 8 h, usage-limit waits at 5 h on the charger only.
- **Privilege.** The sudo rule allows exactly `/usr/bin/pmset -a disablesleep 1` and `0`. The only root code, `watchdog.sh`, is installed root:wheel 755 outside your home folder. The installer refuses to install it if `/usr/local` is writable by you. It reads nothing from your home but one file's timestamp.
- **Remote commands.** Anyone who can post to the inbox topics could otherwise make the Mac run Claude. Every message must carry a SHA-256 signature over a secret only your phone and Mac hold, the topic, a timestamp, a nonce and the payload. Stale messages, unsigned messages and replays are dropped. Commands go through a fixed allow-list, and ideas only start in folders listed in the projects file. Sessions run in normal permission mode, so risky actions still ask you on the phone. The SSH key is limited with `restrict` and a forced command.
- **Leaks.** Alerts carry only states and numbers. Idea prompts do pass through the ntfy server: use reserved topics or self-host ntfy.

## Reporting

Please report problems privately through GitHub's "Report a vulnerability" on this repository, not in a public issue.
