#!/usr/bin/env bash
# Fake worker agent for tests. Started as: bash fake-worker.sh "Read <dir>/brief.md and ..."
prompt=$1
brief=$(printf '%s' "$prompt" | grep -oE '/[^ ]*brief\.md' | head -n 1)
tdir=$(dirname "$brief")
st="$tdir/status"; inbox="$tdir/inbox"
report() { echo "$(date +%s) $1" >> "$st"; }

[ "$(git rev-parse --show-toplevel)" = "$(sed -n 's/^- Worktree (your only place to edit): `\(.*\)`$/\1/p' "$brief")" ] \
  || { report "blocked: launched outside my worktree"; exec bash; }

touch "$MINION_TASK_DIR/.resumable"   # lets `minion resume` take the resume path
case "$prompt" in *restarted*) report "working: resumed"; echo "resumed"; exec bash ;; esac
report "working: started"
if grep -q '^# Task .* (research)' "$brief"; then
  printf 'Answer: 42\n\nEvidence: fake.\n' > "$tdir/report.md"
  printf '<!doctype html><title>What is the answer?</title><h1>Answer: 42</h1>\n' > "$tdir/report.html"
  report "done: the answer is 42"
  exec bash
fi

git commit -q --allow-empty -m "fake change"
report "needs-decision: which color? options red/blue; recommend blue"
echo "waiting for instructions"
while IFS= read -r line; do
  case "$line" in
    *'[minion]'*)
      for f in $(ls "$inbox"/*.msg 2>/dev/null | sort); do
        report "done: answer was $(cat "$f")"
        mv "$f" "$inbox/handled/"
      done ;;
  esac
done
