#!/bin/sh
# The Claude account's rate limits, as statusline.sh last saved them, for
# herdr's tab bar: "Claude 5h 42% (16:00) · 7d 18% (Thu)". Behind a gateway
# with a spend limit it adds "$314/$500", or "spend 63%" before the dollar
# fields arrive. Prints nothing when no window is known, so herdr hides the
# entry.
#
# Each window drops out at its resets_at, because no session may run to
# replace the file after a reset. Until a session gets an API response, a
# number can trail the account's real one, such as use from claude.ai.
set -u

file=${XDG_STATE_HOME:-$HOME/.local/state}/claude-statusline/usage
[ -r "$file" ] || exit 0
read -r five five_at week week_at spend spend_at used limit <"$file" || exit 0

now=$(date +%s) line=
add() { line="${line:+$line · }$1"; }
num() { case ${1:-x} in *[!0-9]*) return 1 ;; esac; }
# A window counts only with a number and a reset still ahead.
live() { num "$1" && num "$2" && [ "$2" -gt "$now" ]; }
at() { LC_ALL=C date -r "$1" "$2"; }

live "${five:-}" "${five_at:-}" && add "5h $five% ($(at "$five_at" +%H:%M))"
live "${week:-}" "${week_at:-}" && add "7d $week% ($(at "$week_at" +%a))"
if live "${spend:-}" "${spend_at:-}"; then
  if num "${used:-}" && num "${limit:-}"; then add "\$$used/\$$limit"; else add "spend $spend%"; fi
fi

[ -n "$line" ] && printf 'Claude %s\n' "$line"
exit 0
