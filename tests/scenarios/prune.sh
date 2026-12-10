#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

"$M" up >/dev/null
"$M" spawn t1 --kind ship --project demo --task "Keep my local commit" >/dev/null
wait_for 15 'grep -q "\[t1\] needs-decision" "$MINION_HOME/sup-received.log" 2>/dev/null'
"$M" done t1 --discard >/dev/null

# prune: evidence decides what is finished, and unlanded work is never deleted
mkdir -p "$T/bin"; printf '#!/bin/sh\ncat "%s/ghstate"\n' "$T" > "$T/bin/gh"; chmod +x "$T/bin/gh"
P() { PATH="$T/bin:$PATH" "$M" prune "$@" 2>&1; }
CL="$MINION_HOME/host/projects/demo"
"$M" spawn p1 --kind ship --project demo --mode headless --agent "$H" --task "a" >/dev/null
"$M" spawn p2 --kind ship --project demo --mode headless --agent "$H" --task "b" >/dev/null
wait_for 15 'idle p1 needs-decision && idle p2 needs-decision'
check "prune keeps live tasks" 'P | grep -q "p1 .*keep: still needs-decision"'
"$M" send p1 push >/dev/null; "$M" send p2 blue >/dev/null
wait_for 15 'idle p1 done && idle p2 done && turn_finished p1 2 && turn_finished p2 2'
P > "$T/prune.dry"
check "prune is a dry run by default" 'grep -q "p1 .*would clean up: worker reported done" "$T/prune.dry" && [ -d "$MINION_HOME/host/worktrees/p1" ]'
check "the dry run already shows cleanup refusing unpushed work" 'grep -q "p2 .*keep: worker reported done, but cleanup refuses: .*not on the remote" "$T/prune.dry"'
P --yes > "$T/prune.1"
check "prune cleans up a finished, pushed task" 'grep -q "p1 .*cleaned up" "$T/prune.1" && [ ! -d "$MINION_HOME/host/worktrees/p1" ]'
check "prune refuses a finished task with unpushed work" 'grep -q "p2 .*not cleaned up: .*not on the remote" "$T/prune.1" && [ -d "$MINION_HOME/host/worktrees/p2" ]'
check "prune deletes a local branch whose work is on the remote" '! git -C "$CL" rev-parse -q --verify refs/heads/minion/p1 >/dev/null'
check "prune keeps the remote branch without --remote" 'git -C "$T/origin.git" rev-parse -q --verify refs/heads/minion/p1 >/dev/null'
"$M" spawn s1 --kind research --project demo --mode headless --agent "$H" --task "c" >/dev/null
"$M" spawn p5 --kind ship --project demo --mode headless --agent "$H" --task "d" >/dev/null
wait_for 15 'idle s1 needs-decision && idle p5 needs-decision'
"$M" send s1 blue >/dev/null; "$M" send p5 push >/dev/null
wait_for 15 'idle s1 done && idle p5 done'
# Report the PR the way a worker does, so the watcher records it (writing the record directly races the watcher).
echo "$(date +%s) pr: https://github.com/example/demo/pull/1" >> "$MINION_HOME/host/tasks/p5/status"; echo OPEN > "$T/ghstate"
wait_for 15 'grep -q "^pr=https://github.com/example/demo/pull/1$" "$MINION_HOME/tasks/p5/meta"'
P --yes > "$T/prune.2"
check "prune keeps a research task that reported done without a report" 'grep -q "s1 .*keep: reported done but wrote no report" "$T/prune.2"'
check "an open PR outranks the worker's done" 'grep -q "p5 .*keep: PR still open" "$T/prune.2" && [ -d "$MINION_HOME/host/worktrees/p5" ]'
"$M" send s1 report >/dev/null
wait_for 15 'idle s1 done && turn_finished s1 3 && [ -s "$MINION_HOME/host/tasks/s1/report.md" ]'
P --yes > "$T/prune.kept"
check "prune keeps a finished research task open by default and says how to close it" 'grep -q "s1 .*kept (research, open until you close it): worker reported done; close it with minion done s1, or add --include-research" "$T/prune.kept" && [ -d "$MINION_HOME/host/worktrees/s1" ] && [ "$(sed -n "s/^state=//p" "$MINION_HOME/tasks/s1/meta")" = done ] && [ -s "$MINION_HOME/host/tasks/s1/report.md" ]'
check "prune usage names --include-research" 'P --nope | grep -q "usage: minion prune .*--include-research" && "$M" help 2>&1 | grep -q "finished research tasks stay open unless --include-research"'
echo MERGED > "$T/ghstate"
git -C "$T/origin.git" update-ref refs/heads/main refs/heads/minion/p1
P --yes --remote --include-research --older-than 0 > "$T/prune.3"
check "prune --include-research cleans up a finished research task" 'grep -q "s1 .*cleaned up: worker reported done" "$T/prune.3"'
check "a merged PR finishes a ship task" 'grep -q "p5 .*cleaned up: PR merged" "$T/prune.3"'
check "--remote deletes branches that landed" '! git -C "$T/origin.git" rev-parse -q --verify refs/heads/minion/p1 >/dev/null && ! git -C "$T/origin.git" rev-parse -q --verify refs/heads/minion/p5 >/dev/null'
check "--older-than deletes old records here and on the host" '[ ! -d "$MINION_HOME/tasks/p1" ] && [ ! -d "$MINION_HOME/host/tasks/p1" ] && [ ! -d "$MINION_HOME/tasks/s1" ]'
check "a ship with unpushed commits keeps its branch and record" 'grep -q "t1 .*keep local branch" "$T/prune.3" && [ -d "$MINION_HOME/tasks/t1" ] && git -C "$CL" rev-parse -q --verify refs/heads/minion/t1 >/dev/null'
check "prune leaves unfinished tasks alone" '[ -d "$MINION_HOME/tasks/p2" ] && [ -d "$MINION_HOME/host/worktrees/p2" ]'

finish
