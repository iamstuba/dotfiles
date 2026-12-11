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
# shows it. A failed fetch prints the last good one, marked stale until a
# fetch succeeds.
#
# The rate limits come from statusline.sh's state file, for an account whose
# status line gets them. Each window drops out at its resets_at, because no
# session may run to replace the file after a reset.
set -u

state=${XDG_STATE_HOME:-$HOME/.local/state}/claude-statusline
now=$(date +%s) line=
add() { line="${line:+$line · }$1"; }
num() { case ${1:-x} in *[!0-9]*) return 1 ;; esac; }

# herdr runs this every 5 seconds. A fetch waits until the last one that got
# an answer is 5 minutes old, and until a session has done something since:
# statusline.sh touches $state/active on each run, and idle sessions spend
# nothing. Spend outside this Mac's sessions, such as on claude.ai, shows at
# the next fetch. After a failed fetch it also waits out a backoff
# in $state/fetch: 5 minutes, doubling up to an hour, or longer when the reply
# sets Retry-After. /usage shares this token's rate limit, and retrying a 429
# every few seconds keeps that limit in place.
at= text= next= backoff=
[ -r "$state/credits" ] && read -r at text <"$state/credits"
[ -r "$state/fetch" ] && read -r next backoff <"$state/fetch"
num "$at" || at=0
num "$next" || next=0
num "$backoff" || backoff=0
active=$(stat -f %m "$state/active" 2>/dev/null)
num "$active" || active=0

# Reports from other clients say the endpoint limits an unknown User-Agent
# harder, so this one names Claude Code.
fetch() {
  tok=$(security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null \
    | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
  ver=$(claude --version 2>/dev/null) ver=${ver%% *}
  code=
  [ -n "$tok" ] && code=$(
    printf 'Authorization: Bearer %s\nanthropic-beta: oauth-2025-04-20\nUser-Agent: claude-code/%s\n' "$tok" "${ver:-2}" \
      | curl -sS -m 8 -H @- -D "$lock/head" -o "$lock/body" -w '%{http_code}' \
        https://api.anthropic.com/api/oauth/usage 2>/dev/null
  )
  # An account without credits answers too, and gets an empty text, so it
  # waits the full 5 minutes like the rest.
  if [ "$code" = 200 ] && fresh=$(jq -r '
      def commas: if length > 3 then (.[:-3] | commas) + "," + .[-3:] else . end;
      def usd: . / 100 | floor | tostring | commas | "$" + .;
      .extra_usage | if .is_enabled == true
        then "\(.used_credits | usd) / \(.monthly_limit | usd) (\(.utilization | floor)%)"
        else "" end' "$lock/body" 2>/dev/null); then
    printf '%s %s\n' "$now" "$fresh" >"$state/credits.$$" && mv -f "$state/credits.$$" "$state/credits"
    rm -f "$state/fetch"
    at=$now text=$fresh
    return
  fi
  retry=$(sed -n 's/^[Rr]etry-[Aa]fter: *\([0-9][0-9]*\).*/\1/p' "$lock/head" 2>/dev/null)
  backoff=$((backoff ? backoff * 2 : 300))
  [ "$backoff" -gt 3600 ] && backoff=3600
  num "$retry" && [ "$retry" -gt "$backoff" ] && backoff=$retry
  printf '%s %s\n' $((now + backoff)) "$backoff" >"$state/fetch"
}

# The lock keeps two runs from fetching at once. One that herdr killed
# mid-fetch leaves it behind, so a lock older than a minute goes.
lock=$state/fetch.lock
if [ $((now - at)) -ge 300 ] && { [ "$at" = 0 ] || [ "$active" -ge "$at" ]; } \
  && [ "$now" -ge "$next" ] && mkdir -p "$state" 2>/dev/null; then
  if mkdir "$lock" 2>/dev/null; then
    fetch
    rm -f "$lock/head" "$lock/body"
    rmdir "$lock"
  elif [ $((now - $(stat -f %m "$lock" 2>/dev/null || echo "$now"))) -gt 60 ]; then
    rm -f "$lock/head" "$lock/body"
    rmdir "$lock" 2>/dev/null
  fi
fi

if [ -n "$text" ]; then
  if [ -e "$state/fetch" ]; then add "$text (stale)"; else add "$text"; fi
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
