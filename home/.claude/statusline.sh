#!/bin/sh
# Claude Code's status line: the model and how full the context window is.
# Inside a herdr pane it also reports the percentage as a pane token, so the
# agent sidebar shows every Claude session's context at once.
#
# The token name carries the level, because herdr's numeric rules need a bare
# number and the sidebar has no literal text to label one. config.toml gives
# ctx_warn and ctx_high their colors; one call sets one name and clears the
# other two.
set -u

input=$(cat)
model=$(printf '%s' "$input" | jq -r '.model.display_name // empty')
# Null before the first API response, so a fresh or cleared session shows no
# stale number.
pct=$(printf '%s' "$input" | jq -r '.context_window.used_percentage // empty | floor')

level=ctx color=
if [ -n "$pct" ]; then
  if [ "$pct" -ge 80 ]; then level=ctx_high color='\033[31m'
  elif [ "$pct" -ge 50 ]; then level=ctx_warn color='\033[33m'
  fi
fi

if [ -n "${HERDR_PANE_ID:-}" ] && command -v herdr >/dev/null 2>&1; then
  set --
  for name in ctx ctx_warn ctx_high; do
    if [ -n "$pct" ] && [ "$name" = "$level" ]; then
      set -- "$@" --token "$name=ctx $pct%"
    else
      set -- "$@" --clear-token "$name"
    fi
  done
  # Its output would land in the status line, and a herdr that is down must
  # not blank the line.
  herdr pane report-metadata "$HERDR_PANE_ID" --source user:claude-ctx "$@" >/dev/null 2>&1 || :
fi

line=$model
if [ -n "$pct" ]; then
  line="${line:+$line · }${color}ctx $pct%${color:+\033[0m}"
fi
printf '%b\n' "$line"
