#!/bin/bash
# Build signed iPhone/Mac Shortcuts for Carry-on from your config: one-tap buttons (Status, Pause,
# Resume, Keep awake, Sleep) and "Carry-on Idea". Each one signs its message the way inbox.sh
# expects and posts it to ntfy. They hold your INBOX_SECRET, so they are written to
# ~/.carry-on/shortcuts, never into this repo. Open them to add them; iCloud syncs them to the iPhone.
set -euo pipefail
# shellcheck source=../libexec/common.sh
. "$(dirname "$0")/../libexec/common.sh"
[ -n "$NTFY_IDEAS_TOPIC" ] && [ -n "$NTFY_CONTROL_TOPIC" ] && [ "${#INBOX_SECRET}" -ge 32 ] \
  || { echo "set NTFY_IDEAS_TOPIC, NTFY_CONTROL_TOPIC and INBOX_SECRET in $CONFIG first" >&2; exit 1; }
OUT="$CO/shortcuts"; mkdir -p "$OUT"; chmod 700 "$OUT"
OBJ=$'\xef\xbf\xbc'   # U+FFFC, the placeholder Shortcuts uses for a variable inside text

esc() { local s=${1//&/&amp;}; s=${s//</&lt;}; printf '%s' "${s//>/&gt;}"; }
out_ref() { printf '<dict><key>Type</key><string>ActionOutput</string><key>OutputUUID</key><string>%s</string><key>OutputName</key><string>%s</string></dict>' "$1" "$2"; }
attach() { printf '<dict><key>Value</key>%s<key>WFSerializationType</key><string>WFTextTokenAttachment</string></dict>' "$1"; }
# text_tokens part...: "lit:<text>" or "out:<uuid>:<name>". Literals here are ASCII, so length = UTF-16 length.
text_tokens() {
  local str="" att="" pos=0 p
  for p in "$@"; do
    case $p in
      lit:*) p=${p#lit:}; pos=$((pos + ${#p})); p=${p//&/&amp;}; p=${p//</&lt;}; str+=${p//>/&gt;} ;;   # not $(esc): that eats trailing newlines
      out:*) p=${p#out:}; str+=$OBJ; att+="<key>{$pos, 1}</key>$(out_ref "${p%%:*}" "${p#*:}")"; pos=$((pos + 1)) ;;
    esac
  done
  printf '<dict><key>Value</key><dict><key>string</key><string>%s</string><key>attachmentsByRange</key><dict>%s</dict></dict><key>WFSerializationType</key><string>WFTextTokenString</string></dict>' "$str" "$att"
}
action() { printf '<dict><key>WFWorkflowActionIdentifier</key><string>is.workflow.actions.%s</string><key>WFWorkflowActionParameters</key><dict>%s</dict></dict>' "$1" "$2"; }
uuid() { uuidgen; }

# build NAME TOPIC PAYLOAD-PARTS... -> signed NAME.shortcut
build() {
  local name=$1 topic=$2; shift 2
  local u_ts u_nonce u_text u_sig u_body nl=$'\n' acts=""
  u_ts=$(uuid); u_nonce=$(uuid); u_text=$(uuid); u_sig=$(uuid); u_body=$(uuid)
  acts+=$PRE_ACTIONS
  # Timestamp as yyyyMMddHHmmss in the phone's local time (Shortcuts has no Unix time; inbox.sh converts it).
  acts+=$(action gettext "<key>UUID</key><string>$u_ts</string><key>WFTextActionText</key><dict><key>Value</key><dict><key>string</key><string>$OBJ</string><key>attachmentsByRange</key><dict><key>{0, 1}</key><dict><key>Type</key><string>CurrentDate</string><key>Aggrandizements</key><array><dict><key>Type</key><string>WFDateFormatVariableAggrandizement</string><key>WFDateFormatStyle</key><string>Custom</string><key>WFDateFormat</key><string>yyyyMMddHHmmss</string></dict></array></dict></dict></dict><key>WFSerializationType</key><string>WFTextTokenString</string></dict>")
  acts+=$(action number.random "<key>UUID</key><string>$u_nonce</string><key>WFRandomNumberMinimum</key><integer>10000000</integer><key>WFRandomNumberMaximum</key><integer>99999999</integer>")
  # signature = sha256(secret \n topic \n ts \n nonce \n payload \n secret); Hash only takes a variable, so build the text first
  acts+=$(action gettext "<key>UUID</key><string>$u_text</string><key>WFTextActionText</key>$(text_tokens "lit:$INBOX_SECRET$nl$topic$nl" "out:$u_ts:Text" "lit:$nl" "out:$u_nonce:Random Number" "lit:$nl" "$@" "lit:$nl$INBOX_SECRET")")
  acts+=$(action hash "<key>UUID</key><string>$u_sig</string><key>WFHashType</key><string>SHA256</string><key>WFInput</key>$(attach "$(out_ref "$u_text" "Text")")")
  acts+=$(action gettext "<key>UUID</key><string>$u_body</string><key>WFTextActionText</key>$(text_tokens "out:$u_ts:Text" "lit: " "out:$u_nonce:Random Number" "lit: " "out:$u_sig:Hash" "lit:$nl" "$@")")
  acts+=$(action downloadurl "<key>WFURL</key><string>$NTFY_SERVER/$topic</string><key>WFHTTPMethod</key><string>POST</string><key>WFHTTPBodyType</key><string>File</string><key>WFRequestVariable</key>$(attach "$(out_ref "$u_body" "Text")")")
  acts+=$(action notification "<key>WFNotificationActionBody</key><string>Sent to your Mac. The reply arrives in ntfy.</string><key>WFNotificationActionTitle</key><string>$(esc "$name")</string>")
  cat > "$OUT/$name.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>WFWorkflowActions</key><array>$acts</array>
<key>WFWorkflowClientVersion</key><string>2605.0.5</string>
<key>WFWorkflowIcon</key><dict><key>WFWorkflowIconGlyphNumber</key><integer>59511</integer><key>WFWorkflowIconStartColor</key><integer>4282601983</integer></dict>
<key>WFWorkflowImportQuestions</key><array/>
<key>WFWorkflowInputContentItemClasses</key><array/>
<key>WFWorkflowMinimumClientVersion</key><integer>900</integer>
<key>WFWorkflowMinimumClientVersionString</key><string>900</string>
<key>WFWorkflowTypes</key><array/>
</dict></plist>
EOF
  plutil -lint -s "$OUT/$name.plist"
  plutil -convert binary1 -o "$OUT/$name.unsigned.shortcut" "$OUT/$name.plist"
  shortcuts sign --mode anyone --input "$OUT/$name.unsigned.shortcut" --output "$OUT/$name.shortcut" 2>/dev/null \
    || { echo "signing $name failed (needs internet and an iCloud account)" >&2; return 1; }
  rm -f "$OUT/$name.plist" "$OUT/$name.unsigned.shortcut"
  echo "$OUT/$name.shortcut"
}

PRE_ACTIONS=""
build "Carry-on Status" "$NTFY_CONTROL_TOPIC" "lit:status"
build "Carry-on Pause" "$NTFY_CONTROL_TOPIC" "lit:pause"
build "Carry-on Resume" "$NTFY_CONTROL_TOPIC" "lit:resume"
build "Carry-on Keep Awake" "$NTFY_CONTROL_TOPIC" "lit:keep 120"
build "Carry-on Sleep" "$NTFY_CONTROL_TOPIC" "lit:sleep"

# Idea: ask for the project and the prompt, then send "project\nprompt".
u_p=$(uuid); u_q=$(uuid)
PRE_ACTIONS=$(action ask "<key>UUID</key><string>$u_p</string><key>WFAskActionPrompt</key><string>Project (from your projects list)</string><key>WFInputType</key><string>Text</string>")
PRE_ACTIONS+=$(action ask "<key>UUID</key><string>$u_q</string><key>WFAskActionPrompt</key><string>What should Claude do?</string><key>WFInputType</key><string>Text</string>")
build "Carry-on Idea" "$NTFY_IDEAS_TOPIC" "out:$u_p:Provided Input" $'lit:\n' "out:$u_q:Provided Input"
