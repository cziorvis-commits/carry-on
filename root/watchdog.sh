#!/bin/bash
# Root safety net: every failure path ends in disablesleep 0.
# Installed root:wheel 755 in /usr/local/libexec/carry-on, never in a home folder.
# Arg 1: the user's home. The only thing read from it is the heartbeat's timestamp.
PATH=/usr/bin:/bin:/usr/sbin:/sbin
[ -n "$CARRY_ON_TEST" ] && PATH="$CARRY_ON_TEST:$PATH"   # tests only; launchd never sets it
hb="$1/.carry-on/heartbeat"
marker="${CARRY_ON_RUN:-/var/run}/carry-on.booted"   # /var/run is emptied at boot

flag() { pmset -g | awk '/SleepDisabled/{print $2; f=1} END{if(!f) print 0}'; }
release() { pmset -a disablesleep 0; logger -t carry-on "watchdog: $1, sleep restored"; }

if [ ! -e "$marker" ]; then
  touch "$marker"; release "boot"; exit 0
fi
[ "$(flag)" = 1 ] || exit 0

t=$(date +%s)
wake=$(sysctl -n kern.waketime 2>/dev/null | sed -nE 's/^\{ sec = ([0-9]+),.*/\1/p')
# launchd jobs pause during sleep, so the heartbeat always looks stale right after wake.
if [ $((t - ${wake:-0})) -ge 120 ]; then
  beat=$(stat -f %m "$hb" 2>/dev/null || echo 0)
  if [ $((t - beat)) -gt 90 ]; then release "heartbeat $((t - beat)) s old"; exit 0; fi
fi

if ioreg -r -k AppleClamshellState -d 1 | grep -q '"AppleClamshellState" = Yes'; then
  level=$(powermetrics -n 1 -i 1000 --samplers thermal 2>/dev/null | sed -nE 's/.*pressure level: *([A-Za-z]+).*/\1/p')
  case "$level" in
    Serious|Critical) release "thermal pressure $level"; pmset sleepnow ;;
  esac
fi
exit 0
