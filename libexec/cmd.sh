#!/bin/bash
# SSH forced command for the phone's Shortcuts key. Only these words get through.
# authorized_keys: restrict,command="/Users/YOU/.carry-on/libexec/cmd.sh" ssh-ed25519 AAAA... phone
set -f
# shellcheck disable=SC2086  # splitting into words is the point
set -- ${SSH_ORIGINAL_COMMAND:-status}
case "$1 $#" in
  "status 1"|"pause 1"|"resume 1"|"sleep 1"|"keepgoing 1"|"off 1") ;;
  "timer 2"|"keep 2") [[ $2 =~ ^[0-9]{1,3}$ ]] || { echo "bad number"; exit 1; } ;;
  "run 2") [[ $2 =~ ^[A-Za-z0-9_-]+$ ]] || { echo "bad project"; exit 1; } ;;
  *) echo "not allowed"; exit 1 ;;
esac
exec "$(dirname "$0")/../bin/carry-on" "$@"
