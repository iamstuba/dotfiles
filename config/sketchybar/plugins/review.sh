#!/opt/homebrew/bin/bash
# This script shows the open, non-draft GitLab review request count on the bar,
# or hides the item on zero, missing login or error.
# `glab` is a Homebrew tool, off SketchyBar's `PATH`. `/usr/bin/jq` is macOS's own.
export PATH=${HOMEBREW_PREFIX:-/opt/homebrew}/bin:$PATH

# Without `GLAB_CONFIG_DIR` a `glab` run before any login writes a second
# config under Application Support. Telemetry doubles every request, and the
# update check prints a notice once a day.
export GLAB_CONFIG_DIR=$HOME/.config/glab-cli GLAB_SEND_TELEMETRY=0 GITLAB_HOST=gitlab.com \
  GLAB_CHECK_UPDATE=false

# This is GitLab's own review count. An MR the user approved or requested
# changes on leaves it until the author re-requests a review.
gitlab_query='{ currentUser { reviewRequestedMergeRequests(state: opened, draft: false, reviewStates: [UNREVIEWED, REVIEW_STARTED, UNAPPROVED]) { count } } }'

hide() { sketchybar --set "$NAME" drawing=off; }

# A missing `glab` fails here too. The config file alone answers, so a Mac with
# no login costs no request.
[[ -n $(glab config get user --host gitlab.com 2>/dev/null) ]] || { hide; exit 0; }

# `glab` exits 1 for every failure, so the script parses its output only on
# success.
json=$(glab api --hostname gitlab.com graphql -f query="$gitlab_query" 2>/dev/null) || { hide; exit 0; }

# A revoked token answers with a null `currentUser`.
count=$(/usr/bin/jq -r '.data.currentUser.reviewRequestedMergeRequests.count // empty' <<<"$json" 2>/dev/null) || { hide; exit 0; }
if [[ $count =~ ^[1-9][0-9]*$ ]]; then
  sketchybar --set "$NAME" drawing=on icon=$'\uf296' label="$count"
else
  hide
fi
exit 0
