#!/bin/sh
# Claude Code's status line: the model, the effort level and the tokens in
# context against the window, such as "Opus 5.5 · Effort: high · Context:
# 130k/1000k". Inside a herdr pane it also reports a pane token such as
# "claude · 20% (14:32)", so the agent sidebar shows every Claude session's
# context at once.
#
# used_percentage counts against the auto-compact window, not the full one,
# so it can exceed tokens/size. The line colors the context by it, since
# auto-compact is the limit that acts, and leaves the number to the sidebar.
#
# The token holds the whole sidebar text, agent name included, because herdr
# colors a token only by its own value and never colors the separators
# between tokens. Its name carries the level, because herdr's numeric rules
# need a bare number. config.toml gives ctx_warn and ctx_high their colors;
# one call sets one name and clears the other two.
#
# The sidebar text also carries the session's estimated cost at list price,
# such as "claude · 20% (14:32) · $1.23". The account's rate limits are the
# same in every session, so they go to a state file instead, which
# ~/.claude/usage.sh prints in herdr's tab bar. The last session to get an API
# response wins, and a session with no limits yet leaves the file alone.
#
# Idle compaction summarizes a long conversation shortly before its one-hour
# prompt cache expires. The line and the sidebar show that expiry as a clock
# time, which stays right while Claude Code is idle and runs nothing. Claude
# Code reruns this script when the cache reaches expires_at, which drops it.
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
  expires=\(.prompt_cache.expires_at // "" | if type == "number" then floor else . end)
  cents=\(.cost.total_cost_usd // 0 | if type == "number" then . * 100 | round else 0 end)
  limits=\([.rate_limits.five_hour.used_percentage, .rate_limits.five_hour.resets_at,
    .rate_limits.seven_day.used_percentage, .rate_limits.seven_day.resets_at,
    .rate_limits.spend_limit.used_percentage, .rate_limits.spend_limit.resets_at,
    .rate_limits.spend_limit.used_usd, .rate_limits.spend_limit.limit_usd]
    | map(if type == "number" then floor | tostring else "-" end) | join(" "))"')"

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

# Cents, because printf's %.2f writes the locale's decimal comma.
cost=
[ "$cents" -gt 0 ] && cost=\$$((cents / 100)).$(printf %02d $((cents % 100)))

# Its own folder, since Claude Code keeps its locks in .../state/claude.
# Claude Code runs this script only when a session does something, so the
# active file's time tells usage.sh whether any spend can have changed since
# its last fetch.
state=${XDG_STATE_HOME:-$HOME/.local/state}/claude-statusline
mkdir -p "$state" 2>/dev/null && : >"$state/active" 2>/dev/null

# One temporary file per run, so two sessions writing at once never leave a
# torn line.
if [ "$limits" != "- - - - - - - -" ]; then
  mkdir -p "$state" 2>/dev/null \
    && printf '%s\n' "$limits" >"$state/usage.$$" 2>/dev/null \
    && mv -f "$state/usage.$$" "$state/usage" 2>/dev/null
fi

if [ -n "${HERDR_PANE_ID:-}" ] && command -v herdr >/dev/null 2>&1; then
  text=claude${pct:+ · $pct%}${compact:+ ($compact)}${cost:+ · $cost}
  set --
  for name in ctx ctx_warn ctx_high; do
    if [ "$name" = "$level" ]; then
      set -- "$@" --token "$name=$text"
    else
      set -- "$@" --clear-token "$name"
    fi
  done
  # Its output would land in the status line, and a herdr that is down must
  # not blank the line.
  herdr pane report-metadata "$HERDR_PANE_ID" --source user:claude-ctx "$@" >/dev/null 2>&1 || :
fi

line=$model
add() { line="${line:+$line · }$1"; }
[ -n "$effort" ] && add "Effort: $effort"
if [ -n "$pct" ] && [ "$size" -gt 0 ]; then
  add "${color}Context: $(((used + 500) / 1000))k/$(((size + 500) / 1000))k${color:+\033[0m}"
fi
[ -n "$compact" ] && add "Idle compact: $compact"
printf '%b\n' "$line"
