#!/usr/bin/env bash
# Fetch PR data via gh CLI and output JSON for the leaderboard app.
# Usage:
#   ./fetch.sh                        # last calendar month, all repos
#   ./fetch.sh --since 2026-01-01 --until 2026-01-31
#   ./fetch.sh --trailing 30          # trailing N days
#   ./fetch.sh --repo code            # single repo
#   ./fetch.sh | pbcopy               # copy to clipboard for pasting into the app

set -euo pipefail

ORG="opendoor-labs"
REPO=""
SINCE=""
UNTIL=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --org) ORG="$2"; shift 2 ;;
    --repo) REPO="$2"; shift 2 ;;
    --since) SINCE="$2"; shift 2 ;;
    --until) UNTIL="$2"; shift 2 ;;
    --trailing)
      UNTIL=$(date +%Y-%m-%d)
      SINCE=$(date -v-"${2}"d +%Y-%m-%d 2>/dev/null || date -d "-${2} days" +%Y-%m-%d)
      shift 2 ;;
    -h|--help)
      echo "Usage: $0 [--org ORG] [--repo REPO] [--since YYYY-MM-DD] [--until YYYY-MM-DD] [--trailing N]"
      exit 0 ;;
    *) echo "Unknown flag: $1" >&2; exit 1 ;;
  esac
done

# Default: last calendar month
if [[ -z "$SINCE" || -z "$UNTIL" ]]; then
  if [[ "$(uname)" == "Darwin" ]]; then
    FIRST_THIS_MONTH=$(date -v1d +%Y-%m-%d)
    UNTIL=$(date -v1d -v-1d +%Y-%m-%d)
    SINCE=$(date -v1d -v-1m +%Y-%m-%d)
  else
    FIRST_THIS_MONTH=$(date -d "$(date +%Y-%m-01)" +%Y-%m-%d)
    UNTIL=$(date -d "$FIRST_THIS_MONTH - 1 day" +%Y-%m-%d)
    SINCE=$(date -d "$FIRST_THIS_MONTH - 1 month" +%Y-%m-%d)
  fi
fi

ORG_PART="org:${ORG}"
if [[ -n "$REPO" ]]; then
  ORG_PART="repo:${ORG}/${REPO}"
fi

SEARCH="${ORG_PART} type:pr created:${SINCE}..${UNTIL}"

>&2 echo "=== PR Leaderboard Fetch ==="
>&2 echo "  Search: ${SEARCH}"
>&2 echo "  Period: ${SINCE} to ${UNTIL}"
>&2 echo ""

QUERY='
query($search: String!, $cursor: String) {
  search(query: $search, type: ISSUE, first: 100, after: $cursor) {
    issueCount
    pageInfo { hasNextPage endCursor }
    nodes {
      ... on PullRequest {
        number
        author { login }
        repository { name }
        createdAt
        mergedAt
        state
        reviews(first: 100) {
          nodes {
            author { login }
            state
            createdAt
          }
        }
        comments(first: 50) {
          nodes {
            author { login }
            createdAt
          }
        }
      }
    }
  }
}
'

ALL_NODES="[]"
CURSOR=""
PAGE=0
TOTAL=0

while true; do
  PAGE=$((PAGE + 1))

  if [[ -z "$CURSOR" ]]; then
    RESULT=$(gh api graphql -f query="$QUERY" -f search="$SEARCH")
  else
    RESULT=$(gh api graphql -f query="$QUERY" -f search="$SEARCH" -f cursor="$CURSOR")
  fi

  if [[ $PAGE -eq 1 ]]; then
    TOTAL=$(echo "$RESULT" | python3 -c "import sys,json; print(json.load(sys.stdin)['data']['search']['issueCount'])")
    >&2 echo "  Found ${TOTAL} PRs"
  fi

  # Extract nodes and append
  BATCH=$(echo "$RESULT" | python3 -c "
import sys, json
data = json.load(sys.stdin)
nodes = [n for n in data['data']['search']['nodes'] if n]
print(json.dumps(nodes))
")
  ALL_NODES=$(python3 -c "
import sys, json
existing = json.loads(sys.argv[1])
batch = json.loads(sys.argv[2])
print(json.dumps(existing + batch))
" "$ALL_NODES" "$BATCH")

  COUNT=$(echo "$ALL_NODES" | python3 -c "import sys,json; print(len(json.load(sys.stdin)))")
  >&2 echo "  Page ${PAGE}: ${COUNT} / ${TOTAL} fetched"

  HAS_NEXT=$(echo "$RESULT" | python3 -c "import sys,json; print(json.load(sys.stdin)['data']['search']['pageInfo']['hasNextPage'])")
  if [[ "$HAS_NEXT" != "True" ]]; then
    break
  fi

  CURSOR=$(echo "$RESULT" | python3 -c "import sys,json; print(json.load(sys.stdin)['data']['search']['pageInfo']['endCursor'])")
done

# Output final JSON wrapper
python3 -c "
import json, sys
nodes = json.loads(sys.argv[1])
output = {
    'meta': {
        'org': sys.argv[2],
        'since': sys.argv[3],
        'until': sys.argv[4],
        'total': len(nodes),
    },
    'prs': nodes,
}
print(json.dumps(output, indent=2))
" "$ALL_NODES" "$ORG" "$SINCE" "$UNTIL"

>&2 echo ""
>&2 echo "  Done! ${COUNT} PRs exported."
>&2 echo "  Pipe to pbcopy or redirect to a file."
