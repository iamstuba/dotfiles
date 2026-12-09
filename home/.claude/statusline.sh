#!/bin/sh
# Claude Code's status line: the model, the effort level and the tokens in
# context against the window, such as "Opus 5.5 · Effort: high · Context:
# 130k/1000k". Inside a herdr pane it also reports the context percentage as a
# pane token, so the agent sidebar shows every Claude session's context at
# once.
#
# used_percentage counts against the auto-compact window, not the full one,
# so it can exceed tokens/size. The line colors the context by it, since
# auto-compact is the limit that acts, and leaves the number to the sidebar.
#
# The token name carries the level, because herdr's numeric rules need a bare
# number and the sidebar has no literal text to label one. config.toml gives
# ctx_warn and ctx_high their colors; one call sets one name and clears the
# other two.
#
# Idle compaction summarizes a long conversation shortly before its one-hour
# prompt cache expires. The line and the sidebar show that expiry as a clock
# time, which stays right while Claude Code is idle and runs nothing. herdr
# drops the token itself at expiry, under a source of its own so the ctx
# tokens stay.
set -u

# Effort is absent for a model without the parameter, and the context fields
# are null or 0 before the first API response, so each part may be empty.
eval "$(jq -r '@sh "model=\(.model.display_name // "")
  effort=\(.effort.level // "")
  pct=\(.context_window.used_percentage // "" | if type == "number" then floor else . end)
  used=\(.context_window.total_input_tokens // 0)
  size=\(.context_window.context_window_size // 0)
  warm=\(.prompt_cache.warm // false)
  ttl=\(.prompt_cache.ttl // "")
  expires=\(.prompt_cache.expires_at // "" | if type == "number" then floor else . end)"')"

level=ctx color=
if [ -n "$pct" ]; then
  if [ "$pct" -ge 35 ]; then level=ctx_high color='\033[31m'
  elif [ "$pct" -ge 20 ]; then level=ctx_warn color='\033[33m'
  fi
fi

# Claude Code's own threshold, read the way it reads it: a positive whole
# number, raised to 100000.
min=${CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS:-}
case $min in '' | *[!0-9]* | 0*) min=200000 ;; esac
[ "$min" -lt 100000 ] && min=100000
now=$(date +%s) compact=
if [ "$warm" = true ] && [ "$ttl" = 1h ] && [ -n "$expires" ] && [ "$expires" -gt "$now" ] && [ "$used" -ge "$min" ]; then
  compact=$(date -r "$expires" +%H:%M)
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
  if [ -n "$compact" ]; then
    set -- --token "compact=compact $compact" --ttl-ms "$(((expires - now) * 1000))"
  else
    set -- --clear-token compact
  fi
  herdr pane report-metadata "$HERDR_PANE_ID" --source user:claude-cache "$@" >/dev/null 2>&1 || :
fi

line=$model
add() { line="${line:+$line · }$1"; }
[ -n "$effort" ] && add "Effort: $effort"
if [ -n "$pct" ] && [ "$size" -gt 0 ]; then
  add "${color}Context: $(((used + 500) / 1000))k/$(((size + 500) / 1000))k${color:+\033[0m}"
fi
[ -n "$compact" ] && add "Idle compact: $compact"
printf '%b\n' "$line"
