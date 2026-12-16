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
    report "needs-decision: review of $pr: Your call: #1 LOW missing field"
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
