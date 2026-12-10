#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

"$M" up >/dev/null

# reopen: bring back a task closed with minion done, resuming the same conversation
"$M" spawn ro1 --kind research --project demo --mode headless --agent "$H" --task "r" >/dev/null
wait_for 15 'idle ro1 needs-decision'
"$M" send ro1 report >/dev/null
wait_for 15 'idle ro1 done && turn_finished ro1 2 && [ -s "$MINION_HOME/host/tasks/ro1/report.md" ]'
check "reopen refuses a task that is not closed" '"$M" reopen ro1 2>&1 | grep -q "ro1 is not closed; nothing to reopen"'
"$M" done ro1 >/dev/null
"$M" reopen ro1 > "$T/reopen.1" 2>&1
check "reopen recreates a research task's worktree at the same path, from the base once its branch is gone" 'grep -q "reopened ro1: worktree from a new branch minion/ro1 from origin/main" "$T/reopen.1" && [ "$(git -C "$MINION_HOME/host/worktrees/ro1" rev-parse --abbrev-ref HEAD)" = minion/ro1 ]'
check "reopen restores the record: open again, in its state from before" '[ "$(sed -n "s/^archived=//p" "$MINION_HOME/tasks/ro1/meta")" = 0 ] && [ "$(sed -n "s/^state=//p" "$MINION_HOME/tasks/ro1/meta")" = done ] && "$M" status | grep -q "^ro1 "'
check "reopen restarts the worker's session and keeps its report" 'tmux has-session -t minion-ro1 && grep -q "Answer: 42" "$MINION_HOME/tasks/ro1/report.md" && [ -s "$MINION_HOME/host/tasks/ro1/report.md" ]'
"$M" send ro1 again >/dev/null
wait_for 15 'grep -q "done: answer was again" "$MINION_HOME/host/tasks/ro1/status" && idle ro1 done && turn_finished ro1 3'
check "a reopened worker continues the same conversation" 'grep -q "done: answer was again" "$MINION_HOME/host/tasks/ro1/status" && [ "$(grep -c "\"turn\":\"first\"" "$MINION_HOME/host/tasks/ro1/transcript.jsonl")" = 1 ]'
"$M" done ro1 >/dev/null
"$M" spawn ro2 --kind ship --project demo --mode headless --agent "$H" --task "s" >/dev/null
wait_for 15 'idle ro2 needs-decision'
"$M" send ro2 push >/dev/null
wait_for 15 'idle ro2 done && turn_finished ro2 2'
H2=$(git -C "$MINION_HOME/host/worktrees/ro2" rev-parse HEAD)
"$M" done ro2 >/dev/null
"$M" reopen ro2 > "$T/reopen.2" 2>&1
check "reopen uses the task's branch when it is still here" 'grep -q "reopened ro2: worktree from its branch minion/ro2;" "$T/reopen.2" && [ "$(git -C "$MINION_HOME/host/worktrees/ro2" rev-parse HEAD)" = "$H2" ]'
"$M" done ro2 >/dev/null; git -C "$MINION_HOME/host/projects/demo" branch -q -D minion/ro2
"$M" reopen ro2 > "$T/reopen.3" 2>&1
check "reopen takes the branch from the remote when the local one is gone" 'grep -q "reopened ro2: worktree from its branch minion/ro2 from the remote" "$T/reopen.3" && [ "$(git -C "$MINION_HOME/host/worktrees/ro2" rev-parse HEAD)" = "$H2" ]'
# No later check needs the watcher. Stop its foreground poll before closing
# the task and editing the archived record.
tmux send-keys -t =minion-watch: C-c
if ! wait_for 10 '! tmux has-session -t =minion-watch 2>/dev/null'; then
  fail "watcher stopped before editing the archived task"
  finish
fi
"$M" done ro2 >/dev/null
mkdir -p "$T/fh"; echo "agent=claude" >> "$MINION_HOME/tasks/ro2/meta"
check "reopen refuses when the Claude conversation is gone, looking where Claude keeps it" 'HOME=$T/fh "$M" reopen ro2 2>&1 | grep -q "cannot reopen ro2: its Claude conversation $T/fh/.claude/projects/$(sed -n "s/^worktree=//p" "$MINION_HOME/tasks/ro2/meta" | sed "s/[^a-zA-Z0-9]/-/g")/.*\.jsonl is gone" && [ ! -e "$MINION_HOME/host/worktrees/ro2" ]'
echo "agent=codex" >> "$MINION_HOME/tasks/ro2/meta"
check "reopen refuses when the Codex conversation is gone" 'HOME=$T/fh "$M" reopen ro2 2>&1 | grep -q "cannot reopen ro2: its Codex conversation (no thread id recorded) is not in ~/.codex/sessions"'
echo "agent=$H" >> "$MINION_HOME/tasks/ro2/meta"
mv "$MINION_HOME/host/tasks/ro2/hl.started" "$T/ro2.started"
check "reopen refuses when the conversation never started" '"$M" reopen ro2 2>&1 | grep -q "cannot reopen ro2: its conversation never started" && [ "$(sed -n "s/^archived=//p" "$MINION_HOME/tasks/ro2/meta")" = 1 ]'
mv "$MINION_HOME/host/tasks/ro2" "$T/ro2.tdir"
check "reopen refuses when the task folder is gone" '"$M" reopen ro2 2>&1 | grep -q "cannot reopen ro2: its task folder .*/tasks/ro2 is gone"'
mv "$T/ro2.tdir" "$MINION_HOME/host/tasks/ro2"; mv "$T/ro2.started" "$MINION_HOME/host/tasks/ro2/hl.started"
check "reopen refuses when the records are gone, and is in the help" '"$M" reopen nosuch 2>&1 | grep -q "cannot reopen nosuch: its records are gone" && "$M" help 2>&1 | grep -q "minion reopen <id> .*bring back a task closed with done"'

finish
