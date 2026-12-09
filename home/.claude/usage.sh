#!/bin/sh
# Claude's usage, such as "Claude $1,646 / $3,800 (43%) · 5h 42% (16:00) · 7d
# 18% (Thu)". Bare, it prints the text and nothing when it knows nothing.
#
# With --sidebar it prints nothing and reports the text as the claude_usage
# token of herdr's first workspace, which sits at the top of the sidebar.
# herdr's tab bar runs it every 5 seconds as a timer, since herdr has no other
# one, and its empty output keeps the tab bar entry hidden. The token expires
# after 30 seconds, so a workspace that stops being first drops it.
#
# The usage credits are what /usage shows under "Usage credits": an account's
# monthly spend at list price against its limit. The status line never gets
# them, so this asks the endpoint /usage itself calls, signed with Claude
# Code's OAuth token from the keychain. The endpoint is undocumented. Its
# extra_usage object holds used_credits and monthly_limit in cents, and
# utilization in percent. The token goes to curl on stdin, so no process list
# shows it. A failed fetch prints the last good one, marked stale once it is
# older than 15 minutes.
#
# The rate limits come from statusline.sh's state file, for an account whose
# status line gets them. Each window drops out at its resets_at, because no
# session may run to replace the file after a reset.
set -u

state=${XDG_STATE_HOME:-$HOME/.local/state}/claude-statusline
now=$(date +%s) line=
add() { line="${line:+$line · }$1"; }
num() { case ${1:-x} in *[!0-9]*) return 1 ;; esac; }

# herdr runs this every few seconds, so a fetch waits until the last good one
# is a minute old.
at= text=
[ -r "$state/credits" ] && read -r at text <"$state/credits"
num "$at" || at=0
credits=
[ $((now - at)) -ge 60 ] && credits=$(
  tok=$(security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null \
    | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
  [ -n "$tok" ] || exit 1
  printf 'Authorization: Bearer %s\nanthropic-beta: oauth-2025-04-20\n' "$tok" \
    | curl -fsS -m 8 -H @- https://api.anthropic.com/api/oauth/usage 2>/dev/null \
    | jq -er '
        def commas: if length > 3 then (.[:-3] | commas) + "," + .[-3:] else . end;
        def usd: . / 100 | floor | tostring | commas | "$" + .;
        .extra_usage | select(.is_enabled == true)
        | "\(.used_credits | usd) / \(.monthly_limit | usd) (\(.utilization | floor)%)"' 2>/dev/null
)
if [ -n "$credits" ]; then
  mkdir -p "$state" 2>/dev/null \
    && printf '%s %s\n' "$now" "$credits" >"$state/credits.$$" 2>/dev/null \
    && mv -f "$state/credits.$$" "$state/credits" 2>/dev/null
  add "$credits"
elif [ -n "$text" ]; then
  if [ $((now - at)) -gt 900 ]; then add "$text (stale)"; else add "$text"; fi
fi

five= five_at= week= week_at= spend= spend_at= used= limit=
[ -r "$state/usage" ] && read -r five five_at week week_at spend spend_at used limit <"$state/usage"
# A window counts only with a number and a reset still ahead.
live() { num "$1" && num "$2" && [ "$2" -gt "$now" ]; }
on() { LC_ALL=C date -r "$1" "$2"; }

live "$five" "$five_at" && add "5h $five% ($(on "$five_at" +%H:%M))"
live "$week" "$week_at" && add "7d $week% ($(on "$week_at" +%a))"
if live "$spend" "$spend_at"; then
  if num "$used" && num "$limit"; then add "\$$used/\$$limit"; else add "spend $spend%"; fi
fi

if [ "${1:-}" = --sidebar ]; then
  ws=$(herdr workspace list 2>/dev/null \
    | jq -r '.result.workspaces[] | select(.number == 1) | .workspace_id' 2>/dev/null)
  [ -n "$ws" ] || exit 0
  if [ -n "$line" ]; then set -- --token "claude_usage=Claude $line"; else set -- --clear-token claude_usage; fi
  herdr workspace report-metadata "$ws" --source user:claude-usage --ttl-ms 30000 "$@" >/dev/null 2>&1
  exit 0
fi
[ -n "$line" ] && printf 'Claude %s\n' "$line"
exit 0
