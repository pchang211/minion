#!/usr/bin/env bash
# Fake headless agent for tests. The runner calls it once per turn:
#   MINION_TURN=first|next bash fake-headless.sh "<prompt>"   or   bash fake-headless.sh --take
tdir=$MINION_TASK_DIR
if [ "$1" = --take ]; then
  echo "fake interactive session; press Enter to hand back"
  while IFS= read -r input; do
    [ "$input" = test-takeover-probe ] || break
    touch "$tdir/fake-takeover-probe"
  done
  exit 0
fi
prompt=$1
turn=$(cat "$tdir/hl.turns")
trap 'touch "$tdir/fake-finished-$turn"' EXIT
report() { echo "$(date +%s) $1" >> "$tdir/status"; }
echo "{\"turn\":\"$MINION_TURN\"}"
if [ "$MINION_TURN" = first ]; then
  brief=$(printf '%s' "$prompt" | grep -oE '/[^ ]*brief\.md' | head -n 1)
  [ "$(git rev-parse --show-toplevel)" = "$(sed -n 's/^- Worktree (your only place to edit): `\(.*\)`$/\1/p' "$brief")" ] \
    || { report "blocked: launched outside my worktree"; exit 0; }
  grep -q '^# Messages' "$brief" || { report "blocked: brief has no headless message rules"; exit 0; }
  git commit -q --allow-empty -m "fake change in $tdir"
  if grep -q '^# Definition of done (review)' "$brief"; then
    pr=$(sed -n 's/^You review the GitHub PR \([^,]*\),.*/\1/p' "$brief")
    if grep -q '^# Finish with a private report' "$brief"; then
      head=$(git rev-parse HEAD~1)
      blocking=false risk=LOW posted='[]' notes='[]' result='No comments posted.'
      if [ "${tdir##*/}" = rv-report-blocker ]; then blocking=true; fi
      if [ "${tdir##*/}" = rv-report-posted ]; then
        risk=MEDIUM
        jq -n --arg commit "$head" '{event: "COMMENT", commit_id: $commit, body: "Fixture comment about the retry loop."}' > "$tdir/review-1.json"
        url=$(gh api repos/acme/demo/pulls/7/reviews --method POST --input "$tdir/review-1.json" | jq -er .html_url) ||
          { report "blocked: fixture review post failed"; exit 1; }
        posted=$(jq -nc --arg url "$url" '[{url: $url, findings: [2]}]')
        notes='[{"n":2,"sev":"MEDIUM","action":"posted","what":"Retries indefinitely","where":"retry.py:5","blocking":false},{"n":3,"sev":"HIGH","action":"already_raised","what":"Data could be lost","where":"jobs.py:9","blocking":true,"raised_by":"dev"}]'
        result="Posted 1 comment ($url)."
      fi
      jq -n --arg pr "$pr" --arg h "$head" --arg risk "$risk" --argjson blocking "$blocking" \
        --argjson posted "$posted" --argjson notes "$notes" '
        {pr: $pr, head: $h, risk: $risk, summary: "Updates the job runner.", posted: $posted,
         findings: ([{n: 1, sev: "LOW", where: "job.py:2", what: "Private <retry note>",
                      action: "report_only", blocking: $blocking}] + $notes)}' > "$tdir/findings.json"
      printf '## Summary\nUpdates the job runner.\n\n## Posted\n%s\n\n## Findings\nPrivate retry note.\n' "$result" > "$tdir/report.md"
      report "done: risk $risk. Updates the job runner. $result"
    else
      report "needs-decision: review of $pr: Your call: #1 LOW missing field"
    fi
  else
    report "needs-decision: which color? recommend blue"
  fi
  exit 0
fi
case "$prompt" in *restarted*) report "working: resumed after restart"; report "paused: resumed"; exit 0 ;; esac
msg=$(printf '%s\n' "$prompt" | sed -n '/^--- message/{n;p;}' | head -n 1)
case "$msg" in
  "Is actual_close_date always set?") report "answer: $msg No: older records may omit it." ;;
  "What about new records?") report "answer: $msg Yes, new records have it." ;;
  "Legacy question?"|"Another legacy question?") report "done: $msg It is optional." ;;
  silent) report "working: thinking"; echo "{\"said\":\"I stopped without reporting\"}" ;;
  sleep) report "working: sleeping"; touch "$tdir/fake-sleeping-$turn"; sleep 30; report "done: slept" ;;
  push) git push -q -u origin HEAD 2>/dev/null; report "done: pushed" ;;
  report) printf 'Answer: 42\n' > "$tdir/report.md"; report "done: wrote report" ;;
  *) report "done: answer was $msg" ;;
esac
