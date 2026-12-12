#!/bin/bash
# <swiftbar.hideAbout>true</swiftbar.hideAbout><swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
# SwiftBar plugin: symlink into your SwiftBar plugin folder.
CO="$HOME/.carry-on"; CLI="$CO/bin/carry-on"
busy=$(grep -l '^busy' "$CO"/sessions/* 2>/dev/null | wc -l | tr -d ' ')
if [ "$(cat "$CO/applied" 2>/dev/null)" = 1 ]; then echo "$busy | sfimage=cup.and.saucer.fill"; else echo "| sfimage=moon.zzz"; fi
echo "---"
"$CLI" status | sed 's/|/¦/g'
echo "---"
echo "Keep awake 2 h | bash=$CLI param1=keep param2=120 terminal=false refresh=true"
echo "Stop keep-awake | bash=$CLI param1=off terminal=false refresh=true"
echo "Idle timer 45 min | bash=$CLI param1=timer param2=45 terminal=false refresh=true"
if [ -f "$CO/cooldown" ]; then echo "Resume Claude | bash=$CLI param1=resume terminal=false refresh=true"
else echo "Pause Claude | bash=$CLI param1=pause terminal=false refresh=true"; fi
echo "Sleep now | bash=$CLI param1=sleep terminal=false"
