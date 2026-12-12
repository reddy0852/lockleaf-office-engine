#!/bin/sh
# Wait for the engine CI run to finish and print a short summary.
# Usage: tools/watch-ci.sh [run-id]   (default: newest run)
# A chained run (the "continue" job) is followed automatically.
R=reddy0852/lockleaf-office-engine
id=${1:-$(gh run list -R $R --limit 1 --json databaseId --jq '.[0].databaseId')}
while :; do
  gh run watch "$id" -R $R -i 300 > /dev/null 2>&1
  c=$(gh run view "$id" -R $R --json conclusion --jq .conclusion)
  echo "run $id: $c ($(gh run view "$id" -R $R --json displayTitle --jq .displayTitle))"
  # did this run dispatch a follow-up (chained cold build)?
  sleep 30
  next=$(gh run list -R $R --limit 1 --json databaseId,event --jq '.[0] | select(.event=="workflow_dispatch") | .databaseId')
  if [ -n "$next" ] && [ "$next" != "$id" ] && [ "$c" = "success" ]; then
    echo "chained -> run $next"; id=$next; continue
  fi
  break
done
if [ "$c" = "success" ]; then
  gh release list -R $R --limit 1
  gh release view -R $R --json tagName,assets --jq '.tagName as $t | .assets[] | "\($t) \(.name) \(.size)"' 2>/dev/null
else
  echo "--- failed steps (last 40 error lines) ---"
  gh run view "$id" -R $R --log-failed 2>/dev/null | grep -iE "error|fail|\*\*\*|not found|undefined reference" | tail -40
fi
