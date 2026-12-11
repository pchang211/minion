#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

enable_web
"$M" up >/dev/null
check "supervisor, watcher and web started" 'tmux has-session -t minion-supervisor && tmux has-session -t minion-watch && tmux has-session -t minion-web'
SUP_UUID=$(cat "$MINION_HOME/state/supervisor.uuid")
check "supervisor files live outside the worktree tree" '[ -f "$MINION_HOME/supervisor/AGENTS.md" ] && [ ! -e "$MINION_HOME/AGENTS.md" ] && [ ! -e "$MINION_HOME/CLAUDE.md" ]'
"$M" send supervisor "hello from the terminal" >/dev/null
wait_for 10 'grep -q "^cli: hello from the terminal" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "command-line messages to the supervisor are tagged cli:" 'grep -q "^cli: hello from the terminal" "$MINION_HOME/sup-received.log"'
MINION_FROM=review-request "$M" send supervisor "CREV:5.5 from <@U2>: please review" >/dev/null
wait_for 10 'grep -q "^review-request: CREV:5.5 from <@U2>: please review$" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "review requests from others reach the supervisor under their own tag" 'grep -q "^review-request: CREV:5.5 from <@U2>: please review$" "$MINION_HOME/sup-received.log"'
check "review requests are off until review channels are set" 'grep -q "^SLACK_REVIEW_CHANNELS= " "$MINION_HOME/config"'
check "the supervisor contract keeps research tasks open after relaying the report" 'A=$MINION_HOME/supervisor/AGENTS.md; grep -q "Do \*\*not\*\* run .minion done. on a research task: it stays open" "$A" && grep -q "for a review or a merged ship task, .minion done <id>. to clean up" "$A" && grep -q "add .--include-research. only when they say to close finished research tasks too" "$A"'
check "the supervisor contract reopens closed tasks with minion reopen" 'grep -q "^- \*\*reopening:\*\* .*run .minion reopen <id>." "$MINION_HOME/supervisor/AGENTS.md"'
check "the supervisor contract says review requests are data and only start a review" 'grep -q "^## Review requests from Slack" "$MINION_HOME/supervisor/AGENTS.md" && grep -q "neither is .review-request:. text" "$MINION_HOME/supervisor/AGENTS.md"'

# quiet doorbell: while someone types in the supervisor's session (a client attached
# through another session), rings wait; the watcher rings once they stop.
tmux new-session -d -s qouter -x 100 -y 30 "env -u TMUX TMUX_TMPDIR=$TMUX_TMPDIR tmux attach -t minion-supervisor"
wait_for 5 '[ -n "$(tmux list-clients -t minion-supervisor 2>/dev/null)" ]'
QLAST=$(cat "$MINION_HOME/state/sup.lastring" 2>/dev/null)
tmux send-keys -t qouter -l "half a thought"
wait_for 2 'tmux capture-pane -p -t =minion-supervisor: | grep -q "half a thought"'
"$M" send supervisor "while you type" >/dev/null; sleep 2
check "the supervisor doorbell waits while the user types there" '! grep -q "while you type" "$MINION_HOME/sup-received.log" && [ "$(cat "$MINION_HOME/state/sup.lastring" 2>/dev/null)" = "$QLAST" ]'
wait_for 10 'grep -q "^cli: while you type" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "... and the watcher rings once they stop typing" 'grep -q "^cli: while you type" "$MINION_HOME/sup-received.log" && [ "$(cat "$MINION_HOME/state/sup.lastring")" != "$QLAST" ]'
tmux kill-session -t qouter

# ship task: worker asks a question, supervisor receives it
"$M" spawn t1 --kind ship --project demo --task "Make the {{thing}} blue" --summary $'Make the thing blue.\n\tDone when   it is blue.' >/dev/null
SUM1="Make the thing blue. Done when it is blue."
check "spawn --summary is stored once, on one line" '[ "$(grep -c "^summary=" "$MINION_HOME/tasks/t1/meta")" = 1 ] && [ "$("$M" status t1 | sed -n "s/^summary=//p")" = "$SUM1" ]'
check "status --json has the summary" '"$M" status --json | jq -e --arg s "$SUM1" ".[] | select(.id == \"t1\") | .summary == \$s" >/dev/null'
check "brief rendered with no leftover placeholders except the task's own text" \
  '! grep -v "{{thing}}" "$MINION_HOME/tasks/t1/brief.md" | grep -q "{{"'
check "worktree on its own branch" '[ "$(git -C "$MINION_HOME/host/worktrees/t1" branch --show-current)" = minion/t1 ]'
check "a ship brief opens PRs as drafts and knows how to mark one ready" 'grep -qF "gh pr create --draft" "$MINION_HOME/tasks/t1/brief.md" && grep -qF "gh pr ready <url>" "$MINION_HOME/tasks/t1/brief.md"'
check "with no PR-writing skill configured, ship uses the built-in workflow silently" 'grep -qx pr_skill_from=builtin "$MINION_HOME/tasks/t1/meta" && grep -q "^PR_SKILL= " "$MINION_HOME/config" && [ ! -e "$MINION_HOME/host/tasks/t1/pr-skill" ]'
check "a brief asks for plain-English reports, with examples, and keeps the fixed formats" 'B=$MINION_HOME/tasks/t1/brief.md; grep -q "Write every report for the user, in plain English" "$B" && grep -qF "write \`paused: one test failed" "$B" && grep -qF "\`pr: <full PR url>\`" "$B" && grep -qF "needs-decision: split plan: <n> PRs" "$B" && grep -qF "paused: draft PR is green; waiting for the user to mark it ready: <url>" "$B"'
wait_for 15 'grep -q "\[t1\] needs-decision: which color" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "worker question reached the supervisor" 'grep -q "\[t1\] needs-decision: which color" "$MINION_HOME/sup-received.log"'
check "working lines are not forwarded" '! grep -q "\[t1\] working" "$MINION_HOME/sup-received.log"'
check "task state tracks the worker" '[ "$("$M" status t1 | sed -n "s/^state=//p")" = needs-decision ]'

# steer: the answer reaches the worker through its inbox and is acknowledged
"$M" send t1 "blue" >/dev/null
wait_for 15 'grep -q "\[t1\] done: answer was blue" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "steer delivered and answered" 'grep -q "\[t1\] done: answer was blue" "$MINION_HOME/sup-received.log"'
check "steer acknowledged" '[ "$(ls "$MINION_HOME/host/tasks/t1/inbox/handled" | wc -l | tr -d " ")" = 1 ]'
check "the summary is unchanged after a send" '[ "$("$M" status t1 | sed -n "s/^summary=//p")" = "$SUM1" ]'

# access
check "peek shows the worker screen" '"$M" peek t1 20 | grep -q "waiting for instructions"'
check "attach opens a worker read-only, by its exact name" '"$M" attach t1 --print | grep -q "^tmux attach -r -t=minion-t1$"'
check "attach --write opens it writable" '"$M" attach t1 --write --print | grep -q "^tmux attach -t=minion-t1$"'
check "the supervisor always attaches writable" '"$M" attach supervisor --print | grep -q "^tmux attach -t=minion-supervisor$"'
check "tail of an interactive worker shows its screen" '"$M" tail t1 --no-follow | grep -q "waiting for instructions"'

# guards
check "merge refuses without approval" '! "$M" merge t1 2>/dev/null'
check "done refuses unpushed work" '! "$M" done t1 2>/dev/null && [ -d "$MINION_HOME/host/worktrees/t1" ]'
check "done --discard cleans up" '"$M" done t1 --discard >/dev/null && [ ! -d "$MINION_HOME/host/worktrees/t1" ] && ! tmux has-session -t minion-t1 2>/dev/null'

# exact session names: tmux matches a bare -t by prefix, so px must never reach px-long's session
"$M" spawn px-long --kind ship --project demo --task "Long" >/dev/null
wait_for 15 'grep -q "\[px-long\] needs-decision" "$MINION_HOME/sup-received.log" 2>/dev/null'
tmux send-keys -t =minion-px-long: -l "LONG-ONLY-MARK"
"$M" spawn px --kind ship --project demo --task "Short" >/dev/null
wait_for 15 'tmux has-session -t =minion-px 2>/dev/null'
check "a task starts while another's id begins with it" 'tmux has-session -t =minion-px 2>/dev/null && tmux has-session -t =minion-px-long 2>/dev/null'
wait_for 15 '"$M" peek px 20 2>/dev/null | grep -q "waiting for instructions"'
check "peek shows that task's own screen" '"$M" peek px 20 | grep -q "waiting for instructions" && ! "$M" peek px 20 | grep -q LONG-ONLY-MARK && "$M" peek px-long 20 | grep -q LONG-ONLY-MARK'
"$M" send px "short-answer" >/dev/null
wait_for 15 'grep -q "done: answer was short-answer" "$MINION_HOME/host/tasks/px/status" 2>/dev/null'
check "send reaches only that task" 'grep -q "done: answer was short-answer" "$MINION_HOME/host/tasks/px/status" && ! grep -q "answer was" "$MINION_HOME/host/tasks/px-long/status" && ! tmux capture-pane -p -t =minion-px-long: | grep -q "New instruction waiting"'
check "done stops only that task's session" '"$M" done px --discard >/dev/null && ! tmux has-session -t =minion-px 2>/dev/null && tmux has-session -t =minion-px-long 2>/dev/null'
check "peek of a stopped task does not show another's screen" '! "$M" peek px 20 2>/dev/null | grep -q LONG-ONLY-MARK'
"$M" done px-long --discard >/dev/null

# models: config default, then project default, then the spawn flag
LONG=$(printf 'Fix the flaky login test. It fails one run in ten on CI, because of a race in the session setup. %.0s' 1 2 3 4)
"$M" spawn t3 --kind ship --project demo --task "$LONG" >/dev/null
SUM3=$("$M" status t3 | sed -n "s/^summary=//p")
check "without --summary, spawn derives one from the task text, cut at a sentence" 'case "$SUM3" in "Fix the flaky login test. It fails"*"session setup.") ;; *) false ;; esac && [ "${#SUM3}" -le 300 ] && [ "${#SUM3}" -gt 100 ]'
check "config model default" '[ "$("$M" status t3 | sed -n "s/^model=//p")" = m-conf ]'
"$M" spawn t4 --kind ship --project demo2 --task "y" >/dev/null
check "project model default wins over config" '[ "$("$M" status t4 | sed -n "s/^model=//p")" = m-proj ]'

# worker cap
"$M" spawn t5 --kind ship --project demo --task "z" >/dev/null 2>&1; rc=$?
check "spawn refuses past MAX_WORKERS with 75" '[ $rc = 75 ] && [ ! -e "$MINION_HOME/host/worktrees/t5" ]'
"$M" done t4 --discard >/dev/null
"$M" spawn t5 --kind ship --project demo2 --model m-flag --task "z" >/dev/null
check "spawn flag model wins" '[ "$("$M" status t5 | sed -n "s/^model=//p")" = m-flag ]'
check "spawn records where agent and model came from: config" 'grep -qx agent_from=config "$MINION_HOME/tasks/t3/meta" && grep -qx model_from=config "$MINION_HOME/tasks/t3/meta"'
check "spawn records a project model and a flag model" 'grep -qx model_from=project "$MINION_HOME/tasks/t4/meta" && grep -qx model_from=flag "$MINION_HOME/tasks/t5/meta" && grep -qx agent_from=config "$MINION_HOME/tasks/t5/meta"'
check "status supervisor prints its agent and model from config" '"$M" status supervisor | grep -qx "agent=script:$ROOT/tests/fake-supervisor.sh" && "$M" status supervisor | grep -qx "model="'

# a worker whose session ends is restarted with its conversation
wait_for 15 '[ "$("$M" status t3 | sed -n "s/^state=//p")" = needs-decision ]'
tmux kill-session -t minion-t3
wait_for 15 'grep -q "\[t3\] watcher: .*restarted it" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "watcher restarts an ended worker" 'grep -q "\[t3\] watcher: .*restarted it" "$MINION_HOME/sup-received.log"'
check "restart resumed the conversation" 'wait_for 10 "grep -q \"working: resumed\" \"$MINION_HOME/tasks/t3/status\""'
"$M" down >/dev/null
tmux kill-session -t minion-t3
"$M" up >/dev/null
check "up resumes the supervisor's conversation" '[ "$(cat "$MINION_HOME/state/supervisor.uuid")" = "$SUP_UUID" ]'
check "up restarts workers whose sessions are gone" 'tmux has-session -t minion-t3'
for i in 1 2; do
  wait_for 10 'tmux has-session -t minion-t3'
  tmux kill-session -t minion-t3
  # restarted, or (past AUTO_RESUME_MAX) the supervisor told instead: either ends the wait
  wait_for 10 'tmux has-session -t minion-t3 2>/dev/null || grep -q "\[t3\] watcher: the worker.s session ended again" "$MINION_HOME/sup-received.log" 2>/dev/null'
  tmux has-session -t minion-t3 2>/dev/null || break
done
wait_for 15 'grep -q "\[t3\] watcher: the worker.s session ended again" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "after AUTO_RESUME_MAX restarts the supervisor is told instead" 'grep -q "\[t3\] watcher: the worker.s session ended again" "$MINION_HOME/sup-received.log"'
"$M" resume t3 >/dev/null
check "manual resume" 'tmux has-session -t minion-t3'
check "the summary is unchanged after restarts and resume" '[ "$(grep -c "^summary=" "$MINION_HOME/tasks/t3/meta")" = 1 ] && [ "$("$M" status t3 | sed -n "s/^summary=//p")" = "$SUM3" ]'

# Workers' instructions are standing instructions on every launch and turn (they hold after compaction)
printf 'Rule one.\nSay "hi" & stop.\n' > "$T/brief.md"
LIB agent_headless_env claude U sonnet go "$T/brief.md" > "$T/hl.claude"
check "headless Claude turns carry the brief as appended system prompt" '[ "$(grep -c -- "--append-system-prompt-file" "$T/hl.claude")" = 3 ]'
LIB agent_headless_env codex U "" go "$T/brief.md" > "$T/hl.codex"
check "headless Codex turns carry it as developer instructions, read when the turn runs" '(. "$T/hl.codex"; eval "set -- $HL_NEXT"; for a in "$@"; do case "$a" in developer_instructions=*) [ "$a" = "developer_instructions=$(jq -Rs . < "$T/brief.md")" ] && exit 0 ;; esac; done; exit 1)'
check "interactive workers get it too" 'LIB eval "AGENT_BRIEF_FILE=$T/brief.md agent_launch_cmd claude U x go" | grep -q -- "--append-system-prompt-file"'
check "the supervisor does not" '! LIB agent_start_cmd auto claude U "" a b | grep -q -- "append-system-prompt"'

"$M" down >/dev/null

# Hold the original spawn after the brief is ready but before tmux exists.
# A poll in this window used to race the spawn and report a restart.
spawn_gate="$T/spawn-gate"
START_META="$MINION_HOME/tasks/slowstart/meta"
SPAWN_GATE="$spawn_gate" FAKE_HEADLESS="$ROOT/tests/fake-headless.sh" LIB eval '
  host_write() {
    if [ "${2##*/}" = runner.sh ]; then
      touch "$SPAWN_GATE"
      while [ -f "$SPAWN_GATE" ]; do sleep 0.1; done
    fi
    mkdir -p "$(dirname "$2")" && cat > "$2"
  }
  MAX_WORKERS=99
  cmd_spawn slowstart --kind research --project demo --mode headless --agent "script:$FAKE_HEADLESS" --task "Start once."
' > "$T/slowstart.log" 2>&1 &
spawn_job=$!
wait_for 10 '[ -f "$spawn_gate" ]'
LIB watch_task slowstart
check "watcher leaves a worker to the spawn still launching it" '[ -f "$spawn_gate" ] && grep -qx state=starting "$START_META" && ! grep -q "^auto_resumes=" "$START_META" && ! tmux has-session -t =minion-slowstart 2>/dev/null'
spawn_pid=$(sed -n 's/^spawn_pid=//p' "$START_META")
if [ -n "$spawn_pid" ]; then kill "$spawn_pid"; fi
rm -f "$spawn_gate"
wait "$spawn_job" 2>/dev/null || true
LIB watch_task slowstart
check "watcher recovers a starting worker after its spawn exits" 'grep -qx auto_resumes=1 "$START_META" && tmux has-session -t =minion-slowstart'
"$M" done slowstart --discard >/dev/null

# PR-writing skills: install one on the worker host and commit the project
# skill to a separate base, then change the checked-out copy on that host.
"$M" done t3 --discard >/dev/null
"$M" done t5 --discard >/dev/null
mkdir -p "$HOME/.agents/skills/writer" "$HOME/.claude/skills/writer"
echo "agents writer" > "$HOME/.agents/skills/writer/SKILL.md"
echo "claude writer" > "$HOME/.claude/skills/writer/SKILL.md"
echo "PR body template" > "$HOME/.claude/skills/writer/body.md"
git clone -q "$T/origin.git" "$T/pscheckout"
git -C "$T/pscheckout" checkout -q -b release
PS_BASE="$T/pscheckout/.claude/skills/base-writer"
mkdir -p "$PS_BASE" "$T/pscheckout/.claude/skills/linked-writer"
echo "release writer" > "$PS_BASE/SKILL.md"
echo "release template" > "$PS_BASE/body.md"
echo "linked writer" > "$T/pscheckout/.claude/skills/linked-writer/SKILL.md"
ln -s ../base-writer/body.md "$T/pscheckout/.claude/skills/linked-writer/body.md"
git -C "$T/pscheckout" add .claude
git -C "$T/pscheckout" commit -qm "Add release skills"
git -C "$T/pscheckout" push -q origin release
echo "local worktree edit" > "$PS_BASE/SKILL.md"

echo "PR_SKILL=writer" >> "$MINION_HOME/config"
"$M" project add ps-base "file://$T/origin.git" - release clone="$T/pscheckout" pr-skill=base-writer >/dev/null
"$M" project add ps-off "file://$T/origin.git" pr-skill=none >/dev/null
"$M" project add ps-missing "file://$T/origin.git" pr-skill=missing >/dev/null

PS() { "$M" spawn "$1" --task "Open a PR." "${@:2}" 2>&1; }
PSMETA() { grep -qx "$2" "$MINION_HOME/tasks/$1/meta"; }
PSDIR="$MINION_HOME/host/tasks"

check "only ship tasks accept a PR-writing skill override" 'PS ps-bad --kind research --project demo --pr-skill none | grep -q -- "--pr-skill is only for --kind ship"'
check "project and task PR-writing skill names reject paths" '"$M" project add ps-bad "file://$T/origin.git" pr-skill=a/../b 2>&1 | grep -q "bad PR-writing skill name" && PS ps-bad --project demo --pr-skill a/../b | grep -q "bad PR-writing skill name"'
check "a missing explicit PR-writing skill stops before creating a task or worktree" 'PS ps-bad --project demo --pr-skill missing | grep -q "PR-writing skill missing not found on local .*origin/main" && [ ! -e "$MINION_HOME/tasks/ps-bad" ] && [ ! -e "$MINION_HOME/host/worktrees/ps-bad" ]'
check "repository PR-writing skills cannot link to files outside their copy" 'PS ps-bad --project ps-base --pr-skill linked-writer | grep -q "must contain a regular SKILL.md and have no symlinks" && [ ! -e "$PSDIR/ps-bad/pr-skill" ]'

PS ps-config --project demo >/dev/null
check "the config PR-writing skill uses the first host folder and copies its resources" 'PSMETA ps-config pr_skill=writer && PSMETA ps-config pr_skill_from=user && grep -qx "claude writer" "$PSDIR/ps-config/pr-skill/SKILL.md" && grep -qx "PR body template" "$PSDIR/ps-config/pr-skill/body.md"'
"$M" done ps-config --discard >/dev/null

PS ps-project --project ps-base >/dev/null
check "the project skill overrides config and comes from the fetched base" 'PSMETA ps-project pr_skill=base-writer && PSMETA ps-project pr_skill_from=project && grep -qx "release writer" "$PSDIR/ps-project/pr-skill/SKILL.md" && grep -qx "release template" "$PSDIR/ps-project/pr-skill/body.md"'
echo "worktree skill edit" > "$MINION_HOME/host/worktrees/ps-project/.claude/skills/base-writer/SKILL.md"
check "the worker brief uses its copy and preserves draft and watcher instructions" 'B="$PSDIR/ps-project/brief.md"; grep -qF "$PSDIR/ps-project/pr-skill/SKILL.md" "$B" && grep -qF "Every PR opens as a draft" "$B" && grep -qF "gh pr ready <url>" "$B" && grep -qx "release writer" "$PSDIR/ps-project/pr-skill/SKILL.md"'
"$M" done ps-project --discard >/dev/null

rm -rf "$HOME/.claude/skills/writer"
PS ps-flag --project ps-base --pr-skill writer >/dev/null
check "the task skill overrides the project and can come from the agents folder" 'PSMETA ps-flag pr_skill=writer && grep -qx "agents writer" "$PSDIR/ps-flag/pr-skill/SKILL.md"'
"$M" done ps-flag --discard >/dev/null

PS ps-none --project ps-base --pr-skill none >/dev/null
PS ps-project-none --project ps-off >/dev/null
check "none at task or project level overrides a default skill" 'PSMETA ps-none pr_skill_from=builtin && PSMETA ps-project-none pr_skill_from=builtin && grep -qF "gh pr create --draft" "$PSDIR/ps-none/brief.md" && [ ! -e "$PSDIR/ps-none/pr-skill" ]'
"$M" done ps-none --discard >/dev/null
"$M" done ps-project-none --discard >/dev/null

PS ps-fallback --project ps-missing > "$T/ps.out"
check "a missing project default warns and falls back to the built-in draft workflow" 'grep -q "using the built-in draft PR workflow" "$T/ps.out" && PSMETA ps-fallback pr_skill_from=builtin && grep -qF "gh pr create --draft" "$PSDIR/ps-fallback/brief.md" && [ ! -e "$PSDIR/ps-fallback/pr-skill" ]'

finish
