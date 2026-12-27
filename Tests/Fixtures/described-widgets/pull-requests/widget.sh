#!/bin/zsh
set -e

if [[ -z "$GITHUB_TOKEN" ]]; then
  print -u2 "Enter your GitHub token under Settings"
  exit 1
fi

print -r -- "header = \"Authorization: Bearer $GITHUB_TOKEN\"" \
  | curl -sf --max-time 8 -K - "https://api.github.com/search/issues?q=is:open+is:pr+review-requested:@me" \
  | /usr/bin/jq -c '{text: "\(.total_count) to review"}'
