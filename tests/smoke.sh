#!/usr/bin/env bash
# End-to-end smoke test with fake agents, a throwaway MINION_HOME, a local bare
# "origin" repo, and a private tmux server (TMUX_TMPDIR) so real sessions are untouched.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
export MINION_HOME="$T/home" TMUX_TMPDIR="$T/tmux"
unset TMUX
mkdir -p "$TMUX_TMPDIR"
M="$ROOT/bin/minion"
fails=0
# Options (environment):
#   SMOKE_TIMING=1      print each check's time: ms since the previous check, so the setup
#                       and waits before it count too, and the slowest at the end. Times are
#                       awake time: a laptop that sleeps mid-run (lid closed) does not count.
#   SMOKE_STEP_SECS=N   a step (anything between two checks) still running after N awake
#                       seconds (default 120) is killed and counted as a failure, named after
#                       the last check that finished, so a hang never stalls the suite
#   SMOKE_ONLY=<regex>  show only the checks whose names match (grep -E), and stop right
#                       after the last of them. Every step before it still runs (checks build
#                       on each other's state), so early checks give the quickest loop.
#   KEEP=1              keep the temp folder
# On macOS the suite holds off idle sleep (caffeinate -i); a closed lid on battery still
# sleeps, which stretches the wall-clock time but not the awake time SMOKE_TIMING shows.
now_ms() {  # awake milliseconds (CLOCK_UPTIME_RAW on macOS; CLOCK_MONOTONIC stops in suspend on Linux)
  perl -MTime::HiRes=clock_gettime -e '$c = eval { Time::HiRes::CLOCK_UPTIME_RAW() } // Time::HiRes::CLOCK_MONOTONIC(); printf "%d\n", clock_gettime($c) * 1000'
}
if [ -n "${SMOKE_TIMING:-}" ]; then last_ms=$(now_ms); start_ms=$last_ms; start_wall=$(date +%s); fi
mkdir -p "$T/smoke"; : > "$T/smoke/times"; echo "start" > "$T/smoke/last"
only_count=0
if [ -n "${SMOKE_ONLY:-}" ]; then   # how many checks (and TUI helper tests) match: stop after the last
  only_count=$(grep -E '^ *(check|pass|fail|t\() *"' "$0" | sed -E 's/^[^"]*"([^"]*)".*/\1/' | grep -cE -- "$SMOKE_ONLY")
  [ "$only_count" -gt 0 ] || { echo "SMOKE_ONLY=$SMOKE_ONLY matches no check" >&2; exit 2; }
fi
shown=0
note() {  # <ok|FAIL> <name>: print the result (and its time), and tell the watchdog we moved on
  printf '%s\n' "$2" > "$T/smoke/last"
  if [ -n "${SMOKE_ONLY:-}" ] && ! printf '%s\n' "$2" | grep -qE -- "$SMOKE_ONLY"; then
    [ "$1" = FAIL ] && fails=$((fails - 1))   # a check outside the pattern does not count
    echo "- $2" >> "$T/smoke/times"; return
  fi
  if [ -n "${SMOKE_TIMING:-}" ]; then
    local t; t=$(now_ms)
    printf '%-4s %6dms %s\n' "$1" $((t - last_ms)) "$2"
    printf '%d %s\n' $((t - last_ms)) "$2" >> "$T/smoke/times"
    last_ms=$t
  else
    printf '%-4s %s\n' "$1" "$2"; echo "- $2" >> "$T/smoke/times"
  fi
  shown=$((shown + 1))
  if [ -n "${SMOKE_ONLY:-}" ] && [ "$shown" -ge "$only_count" ]; then finish; fi
}
pass() { note ok "$1"; }
fail() { fails=$((fails + 1)); note FAIL "$1"; }
finish() {  # the summary; exits 0 when everything shown passed
  [ -f "$T/smoke/hung" ] && fails=$((fails + $(wc -l < "$T/smoke/hung")))
  if [ -n "${SMOKE_TIMING:-}" ]; then
    echo; echo "slowest steps (ms, each ending at the named check):"; sort -rn "$T/smoke/times" | head -n 15
    echo "total: $(( ($(now_ms) - start_ms) / 1000 ))s awake, $(( $(date +%s) - start_wall ))s on the clock"
  fi
  [ -n "${SMOKE_ONLY:-}" ] && echo && echo "SMOKE_ONLY: $shown check(s) matching $SMOKE_ONLY"
  echo
  if [ "$fails" = 0 ]; then echo "all passed"; else echo "$fails failed"; echo "--- supervisor log"; cat "$MINION_HOME/sup-received.log"; echo "--- minion log"; cat "$MINION_HOME/state/minion.log"; cat "$MINION_HOME/state/watch.err" 2>/dev/null; fi
  [ "$fails" = 0 ]; exit
}
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }
wait_for() {  # <seconds> <condition>
  local i=0; while [ $i -lt $(($1 * 4)) ]; do eval "$2" && return 0; sleep 0.25; i=$((i + 1)); done
  [ -n "${SMOKE_TIMING:-}" ] && printf '     (waited %ss in vain for: %s)\n' "$1" "$2"
  return 1
}
# The watchdog: when no check has finished for SMOKE_STEP_SECS, kill whatever the
# suite is running (its child processes; the tmux server is not one) so it goes on,
# and count a failure named after the last check that passed.
descendants() { local c; for c in $(pgrep -P "$1" 2>/dev/null); do echo "$c"; descendants "$c"; done; }
SMOKE_PID=$$
(
  step=${SMOKE_STEP_SECS:-120}; seen=; ticks=0   # 1 s sleeps: they do not run while the machine sleeps
  while kill -0 "$SMOKE_PID" 2>/dev/null; do
    sleep 1
    cur=$(cat "$T/smoke/last" 2>/dev/null)$(wc -l < "$T/smoke/times" 2>/dev/null)
    if [ "$cur" != "$seen" ]; then seen=$cur; ticks=0; continue; fi
    ticks=$((ticks + 1)); [ "$ticks" -ge "$step" ] || continue
    wd=$(cat "$T/smoke/watchdog.pid" 2>/dev/null)
    kids=$(for c in $(pgrep -P "$SMOKE_PID"); do case " $wd " in (*" $c "*) continue ;; esac; descendants "$c"; echo "$c"; done)
    [ -n "$kids" ] || continue
    printf 'FAIL step after "%s" hung for %ss; killing what it was running:\n' "$(cat "$T/smoke/last")" "$step"
    ps -o pid=,ppid=,etime=,command= -p "$(printf '%s\n' $kids | paste -sd, -)" 2>/dev/null | cut -c1-300 | sed 's/^/       /'
    echo x >> "$T/smoke/hung"
    kill $kids 2>/dev/null; sleep 1; kill -9 $kids 2>/dev/null
    ticks=0
  done
) &
WATCHDOG=$!; AWAKE=
# On macOS, hold off idle sleep while the suite runs (it ends with this shell).
command -v caffeinate >/dev/null 2>&1 && { caffeinate -i -w $$ & AWAKE=$!; }
echo "$WATCHDOG $AWAKE" > "$T/smoke/watchdog.pid"
cleanup() {
  kill "$WATCHDOG" $AWAKE 2>/dev/null; wait "$WATCHDOG" $AWAKE 2>/dev/null   # (wait: no job notices from bash 3.2)
  tmux kill-server 2>/dev/null; if [ -n "${KEEP:-}" ]; then echo "kept $T"; else rm -rf "$T"; fi
}
trap cleanup EXIT

# origin repo
git init -q -b main "$T/seed" && git -C "$T/seed" commit -q --allow-empty -m init
git clone -q --bare "$T/seed" "$T/origin.git"

"$M" init >/dev/null
cat >> "$MINION_HOME/config" <<EOF
SUPERVISOR_AGENT="script:$ROOT/tests/fake-supervisor.sh"
WORKER_AGENT="script:$ROOT/tests/fake-worker.sh"
POLL_SECS=1
SUP_QUIET_SECS=5
BABYSIT_SECS=100000
MAX_WORKERS=2
WORKER_MODE=interactive
WORKER_MODEL=m-conf
WEB_PORT=$((20000 + RANDOM % 20000))
EOF
"$M" project add demo "file://$T/origin.git" >/dev/null
"$M" project add demo2 "file://$T/origin.git" - - model=m-proj >/dev/null
check "project registered" '"$M" projects | grep -q "^demo "'
check "project options recorded" '"$M" projects | grep -q "^demo2 .* - - model=m-proj$"'

# hosts: add, and remove only once nothing depends on them
"$M" host add box coder:ws1 >/dev/null
check "host added" '"$M" hosts | grep -q "^box coder:ws1$"'
check "the local host cannot be removed" '! "$M" host remove local 2>/dev/null'
check "removing an unknown host fails" '! "$M" host remove nosuch 2>/dev/null'
"$M" project add onbox "file://$T/origin.git" box >/dev/null
check "host remove refuses while a project defaults to it" '! "$M" host remove box 2>/dev/null && "$M" hosts | grep -q "^box "'
check "project remove works and keeps comments" '"$M" project remove onbox >/dev/null && ! "$M" projects | grep -q "^onbox " && grep -q "^# <name>" "$MINION_HOME/projects.conf"'
check "removing an unknown project fails" '! "$M" project remove onbox 2>/dev/null'
mkdir -p "$MINION_HOME/tasks/onbox1"; printf 'id=onbox1\nkind=research\nproject=onbox\nhost=box\nstate=working\ncreated=1\n' > "$MINION_HOME/tasks/onbox1/meta"
check "host remove refuses while an unfinished task is on it" '"$M" host remove box 2>&1 | grep -q "tasks still on host box: onbox1"'
printf 'archived=1\narchived_at=1\n' >> "$MINION_HOME/tasks/onbox1/meta"; echo /x > "$MINION_HOME/state/hostroot.box"
check "host remove works once nothing uses it" '"$M" host remove box >/dev/null && ! "$M" hosts | grep -q "^box " && [ ! -e "$MINION_HOME/state/hostroot.box" ]'
check "comments in hosts.conf survive a removal" 'grep -q "^# <name>" "$MINION_HOME/hosts.conf"'
check "prune handles tasks on a removed host" '"$M" prune --older-than 0 2>&1 | grep -q "onbox1 .*host box is no longer registered"'
rm -rf "$MINION_HOME/tasks/onbox1"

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
tmux send-keys -t qouter -l "half a thought"; sleep 0.3
"$M" send supervisor "while you type" >/dev/null; sleep 2
check "the supervisor doorbell waits while the user types there" '! grep -q "while you type" "$MINION_HOME/sup-received.log" && [ "$(cat "$MINION_HOME/state/sup.lastring" 2>/dev/null)" = "$QLAST" ]'
wait_for 10 'grep -q "^cli: while you type" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "... and the watcher rings once they stop typing" 'grep -q "^cli: while you type" "$MINION_HOME/sup-received.log" && [ "$(cat "$MINION_HOME/state/sup.lastring")" != "$QLAST" ]'
tmux kill-session -t qouter

# folder pre-trust, against a throwaway HOME
mkdir -p "$T/fakehome" "$T/trustme"
HOME="$T/fakehome" bash "$ROOT/lib/host-trust.sh" claude "$T/trustme"
HOME="$T/fakehome" bash "$ROOT/lib/host-trust.sh" codex "$T/trustme"
TP=$(cd "$T/trustme" && pwd -P)
check "claude folder trust recorded" 'jq -e --arg d "$TP" ".projects[\$d].hasTrustDialogAccepted == true" "$T/fakehome/.claude.json" >/dev/null'
check "codex folder trust recorded" 'grep -qF "[projects.\"$TP\"]" "$T/fakehome/.codex/config.toml"'

# ship task: worker asks a question, supervisor receives it
"$M" spawn t1 --kind ship --project demo --task "Make the {{thing}} blue" --summary $'Make the thing blue.\n\tDone when   it is blue.' >/dev/null
SUM1="Make the thing blue. Done when it is blue."
check "spawn --summary is stored once, on one line" '[ "$(grep -c "^summary=" "$MINION_HOME/tasks/t1/meta")" = 1 ] && [ "$("$M" status t1 | sed -n "s/^summary=//p")" = "$SUM1" ]'
check "status --json has the summary" '"$M" status --json | jq -e --arg s "$SUM1" ".[] | select(.id == \"t1\") | .summary == \$s" >/dev/null'
check "brief rendered with no leftover placeholders except the task's own text" \
  '! grep -v "{{thing}}" "$MINION_HOME/tasks/t1/brief.md" | grep -q "{{"'
check "worktree on its own branch" '[ "$(git -C "$MINION_HOME/host/worktrees/t1" branch --show-current)" = minion/t1 ]'
check "a ship brief opens PRs as drafts and knows how to mark one ready" 'grep -qF "gh pr create --draft" "$MINION_HOME/tasks/t1/brief.md" && grep -qF "gh pr ready <url>" "$MINION_HOME/tasks/t1/brief.md"'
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

# research task: report comes back
"$M" spawn t2 --kind research --project demo --task "What is the answer?" >/dev/null
wait_for 15 'grep -q "\[t2\] done: the answer is 42" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "research task finished" 'grep -q "\[t2\] done" "$MINION_HOME/sup-received.log"'
check "a research task gets the research brief and definition of done" 'grep -q "^# Task t2 (research)" "$MINION_HOME/host/tasks/t2/brief.md" && grep -q "^# Definition of done (research)" "$MINION_HOME/host/tasks/t2/brief.md" && [ "$(sed -n "s/^kind=//p" "$MINION_HOME/tasks/t2/meta")" = research ]'
check "research report readable" '"$M" report t2 | grep -q "Answer: 42"'
# its report page: fetched to the task folder, opened, refused when missing or too big
RP="$MINION_HOME/host/tasks/t2/report.html"
check "research report page is fetched to the task folder" '[ "$("$M" report t2 --html)" = "$MINION_HOME/tasks/t2/report.html" ] && cmp -s "$RP" "$MINION_HOME/tasks/t2/report.html"'
mkdir -p "$T/opener"; printf '#!/bin/sh\necho "$1" > "%s"\n' "$T/opened" > "$T/opener/open"; cp "$T/opener/open" "$T/opener/xdg-open"; chmod +x "$T/opener/open" "$T/opener/xdg-open"
check "report --open opens the page in the browser" 'PATH="$T/opener:$PATH" "$M" report t2 --html --open >/dev/null && [ "$(cat "$T/opened")" = "$MINION_HOME/tasks/t2/report.html" ]'
check "report --open needs --html" '"$M" report t2 --open 2>&1 | grep -q "needs --html"'
# --save: a copy in ~/Downloads by default, or at a path (file or folder); never overwrites without --force
mkdir -p "$T/dl"
check "report --html --save copies the page to ~/Downloads" '[ "$(HOME="$T/userhome" "$M" report t2 --html --save)" = "$T/userhome/Downloads/t2-report.html" ] && cmp -s "$RP" "$T/userhome/Downloads/t2-report.html"'
check "report --save without --html saves report.md" '[ "$(HOME="$T/userhome" "$M" report t2 --save)" = "$T/userhome/Downloads/t2-report.md" ] && grep -q "Answer: 42" "$T/userhome/Downloads/t2-report.md"'
check "report --save into a folder names the file <id>-report.html" '[ "$("$M" report t2 --html --save "$T/dl")" = "$T/dl/t2-report.html" ] && cmp -s "$RP" "$T/dl/t2-report.html"'
check "report --save to a file path, relative paths made absolute" '[ "$(cd "$T/dl" && "$M" report t2 --html --save mine.html)" = "$T/dl/mine.html" ] && cmp -s "$RP" "$T/dl/mine.html"'
echo keep > "$T/dl/mine.html"
check "report --save refuses to overwrite a file" '! "$M" report t2 --html --save "$T/dl/mine.html" >/dev/null 2>"$T/rp.err" && grep -q "already exists; add --force" "$T/rp.err" && [ "$(cat "$T/dl/mine.html")" = keep ]'
check "report --save --force overwrites it" '[ "$("$M" report t2 --html --save "$T/dl/mine.html" --force)" = "$T/dl/mine.html" ] && cmp -s "$RP" "$T/dl/mine.html"'
check "report --save into a missing folder is refused" '! "$M" report t2 --html --save "$T/nope/x.html" >/dev/null 2>"$T/rp.err" && grep -q "no such folder" "$T/rp.err"'
check "report --force needs --save" '"$M" report t2 --force 2>&1 | grep -q "needs --save"'
mv "$RP" "$RP.keep"
check "a research task without a report page says so" '! "$M" report t2 --html >/dev/null 2>"$T/rp.err" && grep -q "t2 has no report page yet" "$T/rp.err"'
head -c 5242881 /dev/zero > "$RP"
check "a report page over 5 MB is refused" '! "$M" report t2 --html >/dev/null 2>"$T/rp.err" && grep -q "t2.s report page is over 5 MB" "$T/rp.err"'
mv "$RP.keep" "$RP"; rm -f "$MINION_HOME/tasks/t2/report.html"
check "research cleanup keeps the report" '"$M" done t2 >/dev/null && grep -q "Answer: 42" "$MINION_HOME/tasks/t2/report.md"'
check "research cleanup keeps the report page" 'grep -q "<h1>Answer: 42</h1>" "$MINION_HOME/tasks/t2/report.html"'
check "a cleaned-up research task's page comes from its local copy" '[ "$("$M" report t2 --html)" = "$MINION_HOME/tasks/t2/report.html" ]'
check "spawn usage and the kind error name research" '"$M" spawn 2>&1 | grep -q "kind ship|research|review" && "$M" spawn zz --kind nope --project demo --task x 2>&1 | grep -q "kind must be ship, research or review"'
check "--kind scout is gone: research replaces it" '"$M" spawn zy --kind scout --project demo --task x 2>&1 | grep -q "kind must be ship, research or review" && ! [ -e "$MINION_HOME/tasks/zy" ]'

# models: config default, then project default, then the spawn flag
LONG=$(printf 'Fix the flaky login test. It fails one run in ten on CI, because of a race in the session setup. %.0s' 1 2 3 4)
"$M" spawn t3 --kind ship --project demo --task "$LONG" >/dev/null
SUM3=$("$M" status t3 | sed -n "s/^summary=//p")
check "without --summary, spawn derives one from the task text, cut at a sentence" 'case "$SUM3" in "Fix the flaky login test. It fails"*"session setup.") ;; *) false ;; esac && [ "${#SUM3}" -le 300 ] && [ "${#SUM3}" -gt 100 ]'
check "research summary defaults to its short task text" '[ "$(sed -n "s/^summary=//p" "$MINION_HOME/tasks/t2/meta")" = "What is the answer?" ]'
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

# web page
PORT=$(sed -n "s/^WEB_PORT=//p" "$MINION_HOME/config" | tail -n 1); W="http://127.0.0.1:$PORT"
wait_for 10 'curl -s -o /dev/null "$W/"'
URL=$("$M" web --url)
check "web refuses without the cookie" '[ "$(curl -s -o /dev/null -w "%{http_code}" "$W/api/tasks")" = 401 ]'
check "web sign-in sets the cookie" 'curl -s -c "$T/jar" -o /dev/null "$URL" && grep -q minion_session "$T/jar"'
check "web lists tasks" 'curl -s -b "$T/jar" "$W/api/tasks" | jq -e ".tasks | map(.id) | index(\"t3\")" >/dev/null'
check "web lists each task's summary" 'curl -s -b "$T/jar" "$W/api/tasks" | jq -e --arg s "$SUM3" ".tasks[] | select(.id == \"t3\") | .summary == \$s" >/dev/null'
check "web page shows summaries as text only" 'P=$(curl -s -b "$T/jar" "$W/"); printf %s "$P" | grep -q "className: \"sum\", textContent: summary" && printf %s "$P" | grep -q "p.about.textContent = t.summary" && ! printf %s "$P" | grep -q "innerHTML.*summary"'
check "web says where each worker runs" 'curl -s -b "$T/jar" "$W/api/tasks" | jq -e ".tasks[] | select(.id == \"t3\") | .place == \"local\" and .runs_on == \"local (this machine)\"" >/dev/null'
check "web reads hosts.conf like host_transport" 'MINION_BIN=x WEB_TOKEN_FILE=/dev/null python3 -I -c "
import sys; sys.path.insert(0, sys.argv[1]); import server as s
c = \"# <name> coder:<workspace>\\nbox coder:ws1\\nodd ssh:x\\n\"
assert [s.where(h, c) for h in (\"local\", \"box\", \"odd\")] == [(\"local\", \"local (this machine)\"), (\"remote\", \"box (Coder workspace ws1)\"), (\"unknown\", \"odd (not in hosts.conf)\")]
assert s.with_places([{\"host\": \"box\"}, \"junk\"], c)[0][\"place\"] == \"remote\"
" "$ROOT/web"'
check "web says each worker's agent and model and where they came from" 'curl -s -b "$T/jar" "$W/api/tasks" | jq -e --arg a "script:$ROOT/tests/fake-worker.sh" ".tasks[] | select(.id == \"t5\") | .agent_text == \"\(\$a) (from config WORKER_AGENT) · model: m-flag (from spawn --model)\"" >/dev/null'
check "web shows the supervisor's agent and model from config" 'curl -s -b "$T/jar" "$W/api/tasks" | jq -e --arg a "script:$ROOT/tests/fake-supervisor.sh" ".supervisor.agent_text == \"\(\$a) (from config SUPERVISOR_AGENT) · model: agent default (no model set in config)\"" >/dev/null'
check "web page draws inline Anthropic, OpenAI and Google logos by the agent, fetching nothing" 'P=$(curl -s -b "$T/jar" "$W/"); printf %s "$P" | grep -q "^  claude: .<path fill=\"currentColor\"" && printf %s "$P" | grep -q "^  codex: .<g fill=\"none\" stroke=\"currentColor\"" && printf %s "$P" | grep -q "^  antigravity: .<path fill=\"currentColor\"" && printf %s "$P" | grep -q "logo(t.agent)" && printf %s "$P" | grep -q "<title>\${agent}</title>" && ! printf %s "$P" | grep -Eq "<img|src=|url\("'
check "web and tui word the agent line the same" 'MINION_BIN=x WEB_TOKEN_FILE=/dev/null python3 -I -c "
import sys; sys.path.insert(0, sys.argv[1]); sys.path.insert(0, sys.argv[2]); import server, tui
recs = [{\"agent\": \"claude\", \"model\": \"o\", \"agent_from\": \"project\", \"model_from\": \"project\", \"project\": \"p\"}, {\"agent\": \"codex\", \"agent_from\": \"flag\", \"model_from\": \"default\"}, {\"agent\": \"claude\", \"model\": \"\"}]
assert all(server.agent_text(r, s) == tui.agent_text(r, s) for r in recs for s in (False, True))
assert server.parse_record(\"agent=claude\nmodel=\njunk\n\") == tui.parse_record(\"agent=claude\nmodel=\n\") == {\"agent\": \"claude\", \"model\": \"\"}
" "$ROOT/web" "$ROOT/tui"'
check "web shows a worker screen" 'curl -s -b "$T/jar" "$W/api/task/t3" | jq -e ".screen | length > 0" >/dev/null'
curl -s -b "$T/jar" -H "Content-Type: application/json" -d '{"id":"t3","text":"from the web"}' "$W/api/send" >/dev/null
check "web steers a worker" 'grep -rq "from the web" "$MINION_HOME/host/tasks/t3/inbox/"'
curl -s -b "$T/jar" -H "Content-Type: application/json" -d '{"id":"supervisor","text":"hi from the page"}' "$W/api/send" >/dev/null
wait_for 10 'grep -q "^web: hi from the page" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "web messages to the supervisor are tagged web:" 'grep -q "^web: hi from the page" "$MINION_HOME/sup-received.log"'
check "web serves a research task's report page, sandboxed by exactly one CSP" 'curl -s -D "$T/rp.h" -o "$T/rp.body" -b "$T/jar" "$W/report/t2" && head -n 1 "$T/rp.h" | grep -q " 200" && grep -q "Answer: 42" "$T/rp.body" && [ "$(grep -ci "^content-security-policy:" "$T/rp.h")" = 1 ] && grep -i "^content-security-policy:" "$T/rp.h" | grep -q "sandbox; default-src .none."'
check "web downloads the markdown report as an attachment, still sandboxed" 'curl -s -D "$T/rp.h" -o "$T/rp.body" -b "$T/jar" "$W/report/t2?download=1" && head -n 1 "$T/rp.h" | grep -q " 200" && cmp -s "$T/rp.body" "$MINION_HOME/tasks/t2/report.md" && ! grep -q "<h1>" "$T/rp.body" && grep -i "^content-type:" "$T/rp.h" | grep -q "text/markdown" && grep -i "^content-disposition:" "$T/rp.h" | grep -q "attachment; filename=\"t2-report.md\"" && [ "$(grep -ci "^content-security-policy:" "$T/rp.h")" = 1 ] && grep -i "^content-security-policy:" "$T/rp.h" | grep -q "sandbox; default-src .none."'
check "a download for a task without a report gets 404" 'curl -s -o "$T/rp.404" -w "%{http_code}" -b "$T/jar" "$W/report/t3?download=1" | grep -q 404 && jq -e ".error | test(\"t3 has no report yet\")" "$T/rp.404" >/dev/null'
check "viewing a report page is not a download" 'curl -s -D "$T/rp.h2" -o /dev/null -b "$T/jar" "$W/report/t2" && ! grep -qi "^content-disposition:" "$T/rp.h2"'
check "a report download needs the sign-in cookie" '[ "$(curl -s -o /dev/null -w "%{http_code}" "$W/report/t2?download=1")" = 401 ]'
check "the report page needs the sign-in cookie" '[ "$(curl -s -o /dev/null -w "%{http_code}" "$W/report/t2")" = 401 ]'
check "a task without a report page gets 404" 'curl -s -o "$T/rp.404" -w "%{http_code}" -b "$T/jar" "$W/report/t3" | grep -q 404 && jq -e ".error | test(\"t3 has no report page yet\")" "$T/rp.404" >/dev/null'
check "the web page links research tasks to their report page" 'curl -s -b "$T/jar" "$W/" | grep -q "/report/\${encodeURIComponent(selected)}" && curl -s -b "$T/jar" "$W/" | grep -q "if (k === \"research\") p.facts.append"'
check "the web page has a markdown Download link for research and review tasks" 'curl -s -b "$T/jar" "$W/" > "$T/page.html" && grep -q "/report/\${encodeURIComponent(selected)}?download=1" "$T/page.html" && grep -q "download: \`\${selected}-report.md\`" "$T/page.html" && grep -q "k === \"research\" || k === \"review\"" "$T/page.html"'
check "the web page shows a finished research task as report ready, kept open" 'curl -s -b "$T/jar" "$W/" > "$T/page.html" && grep -q "const kept = t => t.state === \"done\" && kindOf(t) === \"research\" && t.archived !== \"1\";" "$T/page.html" && grep -q "kept(t) ? \"report ready\" : t.state" "$T/page.html" && grep -q "if (kept(t)) p.facts.append(\" · finished; open until you close it\");" "$T/page.html" && [ "$(grep -c "stateBadge(t)" "$T/page.html")" = 2 ]'
check "the web page shows each kind as a pill with its icon and word" 'curl -s -b "$T/jar" "$W/" > "$T/page.html" && grep -q "ship: { icon: \"🚢\"" "$T/page.html" && grep -q "research: { icon: \"🔬\"" "$T/page.html" && grep -q "review: { icon: \"👀\"" "$T/page.html" && grep -q "\.kind\.research { color:var(--k-research); }" "$T/page.html" && [ "$(grep -c -- "--k-research:" "$T/page.html")" = 2 ]'
check "web rejects a foreign origin" '[ "$(curl -s -o /dev/null -w "%{http_code}" -b "$T/jar" -H "Origin: http://evil.test" -d "{}" "$W/api/send")" = 403 ]'

# terminal UI: refuses without a terminal, pure helpers, and a run in a tmux pane
check "tui needs a terminal" '"$M" tui > "$T/tui.out" 2>&1 </dev/null; [ $? != 0 ] && grep -q "minion tui needs a terminal" "$T/tui.out"'
MINION_BIN="$M" python3 -I - "$ROOT/tui" > "$T/tui-helpers" 2>&1 <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import tui, unicodedata

def t(name, ok):
    print(("ok   " if ok else "FAIL ") + name)

sample = [{"id": "a1", "state": "working", "mode": "headless"}, {"id": "b2", "state": "ready", "mode": "interactive"},
          {"id": "-x", "state": "working"}, {"id": "c3", "state": "done"}]
rows = tui.build_rows(sample)
t("tui rows: supervisor first, then tasks with usable ids", [r["id"] for r in rows] == ["supervisor", "a1", "b2", "c3"])
t("tui counts live tasks like the web page", tui.live_count(sample) == 3)
t("tui shows a finished research task as report ready, kept open, in the success colour",
  tui.shown_state({"kind": "research", "state": "done"}) == "report ready" and tui.state_tone("report ready") == "good"
  and ("State:", None, "report ready (finished; open until you close it with x)") in tui.fact_lines({"kind": "research", "state": "done"}, "local"))
t("tui keeps other states as they are: a ship's done, a working or closed research task",
  (tui.shown_state({"kind": "ship", "state": "done"}), tui.shown_state({"kind": "research", "state": "working"}), tui.shown_state({"kind": "research", "state": "done", "archived": "1"}), tui.shown_state({"kind": "review", "state": "done"})) == ("done", "working", "done", "done")
  and ("State:", None, "?") in tui.fact_lines({}, "local"))
t("tui colours states like the web page", (tui.state_tone("blocked"), tui.state_tone("merged"), tui.state_tone("pr"), tui.state_tone("working")) == ("bad", "good", "warn", None))
t("tui shows control characters as ?", tui.clean("a\x1b[31mb\x07\tc\x7f") == "a?[31mb?\tc?")
t("tui status lines get local times and are cleaned", tui.status_lines("1765000000 working: \x1b]0;x\x07go")[0].endswith(" working: ?]0;x?go"))
t("tui Enter on the supervisor attaches to it", tui.action(rows[0], "enter") == (None, ["attach", "supervisor"]))
t("tui t on the supervisor does nothing", tui.action(rows[0], "t") is None)
t("tui Enter on a worker shows its output", tui.action(rows[1], "enter") == (None, ["tail", "a1", "--all"]))
t("tui output goes to less, at the end and following", tui.view_command(["tail", "a1", "--all"], "/m") == (["/m", "tail", "a1", "--all"], ["less", "-R", "+F", "-Psa1 · F follow · Ctrl-C stop following · q back"]))
tv, _ = tui.view_command(["tail", "a1", "--all"], "/m", "Connecting to x")
t("tui the connecting line is less's first line", tv[:2] == ["sh", "-c"] and tv[3:] == ["sh", "Connecting to x", "/m", "tail", "a1", "--all"])
p, a = tui.action(rows[1], "t")
t("tui t on a headless task asks first", a == ["take", "a1"] and p.startswith("Take over a1? Minion pauses its messages") and p.endswith("[y/N]"))
t("tui t on an interactive task takes without asking", tui.action(rows[2], "t") == (None, ["take", "b2"]))
p, a = tui.action(rows[1], "e")
t("tui e on a headless task asks, then edits", a == ["edit", "a1"] and p.startswith("Edit a1's worktree? It goes on hold") and p.endswith("[y/N]"))
t("tui e refuses the supervisor, interactive tasks and reviews", tui.action(rows[0], "e") == ("the supervisor has no worktree to edit", None)
  and tui.action(rows[2], "e") == ("b2 runs interactively; talk to it with: minion attach b2 --write", None)
  and tui.action({"id": "r1", "kind": "review", "mode": "headless"}, "e") == ("review tasks keep the PR head read-only; nothing to edit", None))
t("tui v on a research task opens its report page", tui.action({"id": "s9", "kind": "research"}, "v") == (None, ["report", "s9", "--html", "--open"]))
t("tui d on a research or review task saves its markdown report", tui.action({"id": "s9", "kind": "research"}, "d") == (None, ["report", "s9", "--save"])
  and tui.action({"id": "r1", "kind": "review"}, "d") == (None, ["report", "r1", "--save"]))
t("tui v: only research tasks have a report page", all(tui.action(r, "v") == ("only research tasks have a report page", None)
  for r in (rows[0], {"id": "x1", "kind": "ship"}, {"id": "r1", "kind": "review"})))
t("tui d: only research and review tasks have a report", all(tui.action(r, "d") == ("only research and review tasks have a report", None)
  for r in (rows[0], {"id": "x1", "kind": "ship"})))
t("tui facts: a research task says v opens its report and d downloads the markdown, a review only d",
  ("Report:", None, "v open in your browser · d download (markdown)") in tui.fact_lines({"kind": "research"}, "local")
  and ("Report:", None, "d download (markdown)") in tui.fact_lines({"kind": "review"}, "local")
  and not any(l == "Report:" for l, _, _ in tui.fact_lines({"kind": "ship"}, "local")))
t("tui key hints list v and d", "v report" in tui.KEYS and "d download" in tui.KEYS)
t("tui mode shows an edit hold", tui.mode_text({"mode": "headless"}, "editing") == "headless (on hold: minion edit)")
t("tui outside tmux runs the command on the terminal", tui.session_command(["attach", "a1"], False, "/m", "/h") == ["/m", "attach", "a1"])
t("tui inside tmux opens a new window, quoted", tui.session_command(["attach", "a1"], True, "/my m", "/h") == ["tmux", "new-window", "-n", "a1", "env -u TMUX MINION_HOME=/h '/my m' attach a1"])
t("tui inside tmux an edit window waits for Enter before it closes", tui.session_command(["edit", "a1"], True, "/m", "/h")[-1] == "env -u TMUX MINION_HOME=/h /m edit a1; printf '\\n%s' 'Press Enter to go back to minion tui.'; read _")
t("tui inside tmux the new window prints the connecting line first", tui.session_command(["take", "a1"], True, "/m", "/h", "Connecting to x")[-1] == "printf '%s\\n' 'Connecting to x'; env -u TMUX MINION_HOME=/h /m take a1")
t("tui timing log: off by default, a path as given, else state/tui-timing.log", (tui.timing_file("", tui.Path("/h")), tui.timing_file("0", tui.Path("/h")), tui.timing_file("/x/t.log", tui.Path("/h")), tui.timing_file("1", tui.Path("/h"))) == (None, None, tui.Path("/x/t.log"), tui.Path("/h/state/tui-timing.log")))
conf = "# <name> coder:<workspace>\nbox coder:ws1\nodd ssh:x\n"
t("tui reads transports like host_transport", [tui.host_transport(h, conf) for h in ("local", "box", "odd", "none")] == ["local", "coder:ws1", None, None])
t("tui emoji: 💻 local, ☁️ Coder, letters without UTF-8", (tui.icon("local", True), tui.icon("remote", True), tui.icon("remote", False), tui.icon("unknown", True)) == ("💻", "☁️", "R", "?"))
t("tui draws emoji only on UTF-8 terminals unless turned off", (tui.emoji_ok({}, "UTF-8"), tui.emoji_ok({"MINION_TUI_EMOJI": "0"}, "UTF-8"), tui.emoji_ok({}, "US-ASCII")) == (True, False, False))
t("tui connecting line for Coder workers only", tui.connecting_line("box", "coder:ws1", True) == "Connecting to ☁️ box (Coder workspace ws1)…" and tui.connecting_line("local", "local", True) is None)
ship = {"kind": "ship", "project": "p", "host": "box", "agent": "claude", "model": "opus", "branch": "minion/a1", "mode": "headless", "state": "pr",
        "prs": [{"url": "u1", "state": "OPEN"}, {"url": "u2", "state": "MERGED"}]}
t("tui facts: labelled, one per line", tui.fact_lines(ship, "coder:ws1") == [
    ("Runs on:", "remote", "box (Coder workspace ws1)"), ("Type:", "ship", "ship (code change → PR)"), ("Project:", None, "p"),
    ("Agent:", None, "claude · model: opus"), ("PR:", None, "u1 (OPEN)"), ("", None, "u2 (MERGED)"), ("Branch:", None, "minion/a1"),
    ("Mode:", None, "headless"), ("State:", None, "pr")])
rv = {l: (w, x) for l, w, x in tui.fact_lines({"kind": "review", "host": "local", "review_pr": "u9", "mode": "headless"}, "local", "interactive")}
t("tui facts: a review shows the PR it reviews, a local worker, taken over", rv["Runs on:"] == ("local", "local (this machine)") and rv["Type:"][1] == "review (reviews a PR)" and rv["Reviews:"][1] == "u9" and "PR:" not in rv and rv["Mode:"][1].startswith("taken over · end it: /exit or Ctrl-D"))
t("tui take state comes from status --json, for any host", [tui.take_turn({"take": k}) for k in ("live", "pending", "editing", "", None)] == ["interactive", "pending", "editing", "", ""])
t("tui mode of a taken-over worker counts its waiting messages and says how to end it",
  tui.mode_text({"id": "h9", "mode": "headless", "queued": 2}, "interactive") == "taken over · 2 messages waiting · end it: /exit or Ctrl-D in its session, or minion release h9"
  and tui.mode_text({"mode": "headless", "queued": 0}, "") == "headless" and tui.mode_text({"mode": "interactive", "queued": 1}) == "interactive · 1 message waiting")
t("tui take marker: TAKEN (loud) with the waiting count; pending and edit hold quiet; none otherwise",
  tui.take_tag({"mode": "headless", "take": "live", "queued": 3}) == ("TAKEN +3", True)
  and tui.take_tag({"mode": "headless", "take": "live", "queued": 1}, long=True) == ("TAKEN OVER · 1 message waiting", True)
  and tui.take_tag({"mode": "headless", "take": "pending", "queued": 2}) == ("taking", False)
  and tui.take_tag({"mode": "headless", "take": "editing", "queued": 0}, long=True) == ("ON HOLD: EDIT", False)
  and tui.take_tag({"mode": "headless", "take": ""}) is None and tui.take_tag({"mode": "interactive", "take": "live"}) is None)
t("tui t goes straight back into a worker already taken over", tui.action({"id": "h9", "mode": "headless", "take": "live"}, "t") == (None, ["take", "h9"])
  and tui.action({"id": "h9", "mode": "headless", "take": ""}, "t")[0].startswith("Take over h9?"))
t("tui facts: unknown hosts and interactive workers", tui.fact_lines({"kind": "research", "host": "gone", "mode": "interactive"}, None)[0] == ("Runs on:", "unknown", "gone (not in hosts.conf)") and ("Mode:", None, "interactive") in tui.fact_lines({"mode": "interactive"}, "local"))
t("tui kind badges: 🚢 ship, 🔬 research, 👀 review, two cells each; letters without emoji", [tui.icon(k, True) for k in ("ship", "research", "review")] == ["🚢", "🔬", "👀"]
  and all(unicodedata.east_asian_width(m) == "W" and len(m) == 1 for m in tui.KIND_ICONS.values())
  and [tui.icon(k, False) for k in ("ship", "research", "review")] == ["sh", "rs", "rv"])
t("tui kind badges differ from each other and from the place icons", len(set(tui.ICONS.values())) == len(tui.ICONS) and len(set(tui.PLAIN_ICONS.values())) == len(tui.PLAIN_ICONS))
t("tui facts: the type line carries the kind's badge and says what it produces", [next(f for f in tui.fact_lines({"kind": k}, "local") if f[0] == "Type:") for k in ("ship", "research", "review")]
  == [("Type:", "ship", "ship (code change → PR)"), ("Type:", "research", "research (investigation → report)"), ("Type:", "review", "review (reviews a PR)")])
t("tui facts: an unknown kind gets no badge", ("Type:", None, "odd") in tui.fact_lines({"kind": "odd"}, "local") and ("Type:", None, "?") in tui.fact_lines({}, "local"))
t("tui agent line: where the agent and model came from", tui.agent_text({"agent": "claude", "model": "opus", "agent_from": "config", "model_from": "project", "project": "app"}) == "claude (from config WORKER_AGENT) · model: opus (from project app)")
t("tui agent line: flags, and the agent's default model", tui.agent_text({"agent": "codex", "model": "", "agent_from": "flag", "model_from": "default"}) == "codex (from spawn --agent) · model: agent default (no model set)" and tui.agent_text({"agent": "c", "model": "m", "agent_from": "flag", "model_from": "flag"}) == "c (from spawn --agent) · model: m (from spawn --model)")
t("tui agent line: older tasks show no source", tui.agent_text({"agent": "claude", "model": ""}) == "claude · model: agent default" and tui.agent_text({"agent": "claude", "model": "x"}) == "claude · model: x")
t("tui agent line: the supervisor's from config", tui.agent_text({"agent": "codex", "model": ""}, True) == "codex (from config SUPERVISOR_AGENT) · model: agent default (no model set in config)" and tui.agent_text({"agent": "claude", "model": "o"}, True) == "claude (from config SUPERVISOR_AGENT) · model: o (from config SUPERVISOR_MODEL)")
t("tui agent marks: ✻ claude, ֎ codex, ✦ antigravity, one cell each; none for other agents or without emoji", (tui.agent_mark("claude", True), tui.agent_mark("codex", True), tui.agent_mark("antigravity", True), tui.agent_mark("script:x", True), tui.agent_mark("claude", False), tui.agent_mark(None, True)) == ("✻ ", "֎ ", "✦ ", "", "", "")
  and all(unicodedata.east_asian_width(m) == "N" and not unicodedata.combining(m) for m in tui.AGENT_MARKS.values()))
t("tui facts put the agent mark before the agent line when emoji are on", ("Agent:", None, "֎ codex · model: agent default") in tui.fact_lines({"agent": "codex"}, "local", "", True)
  and ("Agent:", None, "codex · model: agent default") in tui.fact_lines({"agent": "codex"}, "local", "", False))
t("tui facts show the agent line", ("Agent:", None, "claude (from config WORKER_AGENT) · model: agent default (no model set)") in tui.fact_lines({"agent": "claude", "agent_from": "config", "model_from": "default"}, "local"))
tw, ts = tui.message_template("a1"), tui.message_template("supervisor")
t("tui m: the template says who gets it and how", "# Message to a1." in tw and "# Delivered as a1's next turn; it doesn't interrupt the current one." in tw and "tagged tui:" in ts and all(l.startswith("#") for l in tw.strip().splitlines()))
t("tui m: comment lines are left out, an empty message cancels", tui.message_text(tw + "go left\n\n  # not a comment\n#x\n") == "go left\n\n  # not a comment" and tui.message_text(tw) is None and tui.message_text(" \n") is None)
t("tui m: $VISUAL, then $EDITOR, then vi", (tui.editor_command({"VISUAL": "code -w", "EDITOR": "nano"}), tui.editor_command({"EDITOR": "nano"}), tui.editor_command({"VISUAL": ""})) == (["code", "-w"], ["nano"], ["vi"]))
t("tui m: sends with minion send <id> - (text on stdin)", tui.send_argv("a1", "/m") == ["/m", "send", "a1", "-"])
t("tui facts: the summary comes first, wrapped like any fact; none for older tasks", tui.fact_lines({"summary": "Fix it. Done when green.", "host": "local"}, "local")[:2] == [("Summary:", None, "Fix it. Done when green."), ("Runs on:", "local", "local (this machine)")]
  and tui.fact_lines({"host": "local"}, "local")[0][0] == "Runs on:")
cjk = "日本語のテキストは二列を使います。" * 5
t("tui wraps by terminal columns: wide characters count two, nothing is lost", all(tui.text_width(l) <= 20 for l in tui.wrap(cjk, 20)) and "".join(tui.wrap(cjk, 20)) == cjk
  and tui.wrap("ab cd " * 5, 10) == ["ab cd ab", "cd ab cd", "ab cd ab", "cd"])
mixed = "I 🔬 looked at 🚢🚢🚢 and " + "x" * 50 + " then 長い状態の行です"
t("tui wraps emoji and long words within the width", all(tui.text_width(l) <= 16 for l in tui.wrap(mixed, 16)) and "".join(tui.wrap(mixed, 16)).replace(" ", "") == mixed.replace(" ", ""))
t("tui cuts text to columns, drops emoji selectors and expands tabs", (tui.fit("日本語", 5), tui.fit("ab日", 3), tui.fit("abc", 9), tui.drawn("☁️ x\ty"), tui.text_width("🚢a☁️")) == ("日本", "ab", "abc", "☁ x y", 4))
t("tui x on the supervisor says it can't be closed", tui.action(rows[0], "x") == ("the supervisor can't be closed; stop everything with: minion down", None))
t("tui x on a closed or cleaned-up task says so", tui.action({"id": "z1", "state": "closed"}, "x") == ("z1 is already closed", None)
  and tui.action({"id": "z2", "state": "done", "archived": "1"}, "x") == ("z2 is already closed", None))
p, a = tui.action(rows[1], "x")
t("tui x on a worker asks first, then runs minion done", a == ["done", "a1"] and p == "Close a1? This stops the worker and removes its worktree. [y/N]")
t("tui key hints list x close", "x close" in tui.KEYS)
t("tui reads minion done: closed, refused with the reason, or failed",
  tui.close_result(0, "cleaned up a1\n", "") == ("ok", "cleaned up a1")
  and tui.close_result(1, "", "minion: not cleaning up a1: 2 commit(s) on minion/a1 (x) not pushed (use --discard only if that work should be thrown away)\n") == ("refused", "2 commit(s) on minion/a1 (x) not pushed")
  and tui.close_result(1, "", "minion: cleanup of a1 failed: boom\n") == ("failed", "cleanup of a1 failed: boom")
  and tui.close_result(1, "", "") == ("failed", "minion done failed (1)"))
t("tui the discard confirmation gives the reason and asks for the id", tui.discard_prompt("a1", "2 commit(s) not pushed").startswith("Not closed: 2 commit(s) not pushed. ") and "type a1 and press Enter" in tui.discard_prompt("a1", "x"))
t("tui PRs with their states, or the single pr", tui.pr_lines({"prs": [{"url": "u1", "state": "OPEN"}]}) == ["u1 (OPEN)"] and tui.pr_lines({"prs": [], "pr": "u2"}) == ["u2"])
PY
while read -r res name; do if [ "$res" = ok ]; then pass "$name"; else fail "$name"; fi; done < "$T/tui-helpers"
grep -q "^ok   tui PRs" "$T/tui-helpers" || { fail "tui helpers ran"; cat "$T/tui-helpers"; }
tmux new-session -d -s tuitest -x 120 -y 30 "$(printf '%q ' "$M") tui"
wait_for 10 'tmux capture-pane -p -t tuitest 2>/dev/null | grep -q "^minion · .* task(s), "'
check "tui lists the supervisor and tasks, local ones with 💻 and their kind's badge" 'tmux capture-pane -p -t tuitest | grep -q "^ supervisor" && tmux capture-pane -p -t tuitest | grep -qE "^ (💻 🚢 |L  sh )t3 "'
tmux capture-pane -p -t tuitest > "$T/tui.screen"
check "tui shows the supervisor's agent and model" 'grep -q "│ Agent: script:" "$T/tui.screen" && grep -q "SUPERVISOR_AGENT)" "$T/tui.screen" && grep -q "agent default" "$T/tui.screen"'
check "tui emoji keep the columns straight" 'python3 -I "$ROOT/tests/columns.py" "$T/tui.screen" │ 34'
tmux send-keys -t tuitest Down
wait_for 10 'tmux capture-pane -p -t tuitest | grep -q "│ Summary: "'
check "tui shows the selected task's summary first in its facts" 'tmux capture-pane -p -t tuitest | awk "/│ Summary: /{s=NR} /│ Runs on:/{r=NR} END{exit !(s && r > s)}"'
tmux send-keys -t tuitest Up
wait_for 10 'tmux capture-pane -p -t tuitest | grep -q "│ supervisor · Enter"'
tmux send-keys -t tuitest Enter
wait_for 10 'tmux list-windows -t tuitest -F "#W" | grep -q "^supervisor$"'
check "tui inside tmux opens the session in a new window and keeps running" 'tmux list-windows -t tuitest -F "#W" | grep -q "^supervisor$" && tmux capture-pane -p -t tuitest:0 | grep -q "^ supervisor"'
tmux kill-window -t tuitest:supervisor 2>/dev/null
tmux send-keys -t tuitest:0 q
wait_for 10 '! tmux has-session -t tuitest 2>/dev/null'
check "tui quits on q" '! tmux has-session -t tuitest 2>/dev/null'
# Long summaries and status lines with wide characters stay inside the detail pane:
# a fake minion and home, so this doesn't depend on the live tasks above.
mkdir -p "$T/wide/home/tasks/w1"
printf '#!/bin/sh\n[ "$1 $2" = "status --json" ] && cat "%s"\nexit 0\n' "$T/wide/status.json" > "$T/wide/minion"
chmod +x "$T/wide/minion"
python3 -I - "$T/wide" <<'PY'
import json, sys
d = sys.argv[1]
summary = "日本語のテキストは二列を使います。" * 4 + " then 🚢🚢 and ☁️ " * 3 + "x" * 150
json.dump([{"id": "w1", "kind": "ship", "host": "local", "mode": "headless", "state": "working", "summary": summary},
           {"id": "taken-over-with-a-very-long-task-id", "kind": "ship", "host": "local", "mode": "headless", "state": "paused", "take": "live", "queued": 3},
           {"id": "w3", "kind": "research", "host": "local", "mode": "headless", "state": "working", "take": "editing", "queued": 0}], open(d + "/status.json", "w"))
open(d + "/home/tasks/w1/status", "w").write("1765000000 working: " + "長い状態の行です、" * 15 + "\n1765000001 paused: I 🔬 looked ☁️ at it " + "word " * 40 + "\n")
PY
tmux new-session -d -s tuiwide -x 90 -y 30 "MINION_TUI_TIMING=$(printf '%q' "$T/wide/timing.log") MINION_HOME=$(printf '%q' "$T/wide/home") MINION_BIN=$(printf '%q' "$T/wide/minion") python3 -I $(printf '%q' "$ROOT/tui/tui.py")"
wait_for 10 'tmux capture-pane -p -t tuiwide 2>/dev/null | grep -q "^minion · .* task(s), "'
tmux send-keys -t tuiwide Down
wait_for 10 'tmux capture-pane -p -t tuiwide | grep -q "│ Summary: "'
sleep 0.5
tmux capture-pane -p -t tuiwide > "$T/tui-wide.screen"
check "tui wraps long lines with wide characters inside the detail pane" 'python3 -I "$ROOT/tests/columns.py" "$T/tui-wide.screen" │ 34 && [ "$(sed -n "2,29p" "$T/tui-wide.screen" | grep -vc "│")" = 0 ] && grep -q "│ Summary:  日本語" "$T/tui-wide.screen" && grep -q "paused: I 🔬 looked" "$T/tui-wide.screen"'
tmux send-keys -t tuiwide Down
wait_for 10 'tmux capture-pane -p -t tuiwide | grep -q "TAKEN OVER · 3 messages waiting"'
sleep 0.5
tmux capture-pane -p -t tuiwide > "$T/tui-take.screen"
check "tui marks a taken-over task in its row (over a long id) and its detail, with the waiting count; an edit hold more quietly" 'grep -qE "^ .* taken-ove TAKEN \+3 paused +│" "$T/tui-take.screen" && grep -q "│  TAKEN OVER · 3 messages waiting" "$T/tui-take.screen" && grep -qE "^ .* w3 +edit working +│" "$T/tui-take.screen" && ! grep -q "(taken)" "$T/tui-take.screen" && python3 -I "$ROOT/tests/columns.py" "$T/tui-take.screen" │ 34'
check "tui MINION_TUI_TIMING logs the first paint, each minion call and when tasks show" 'grep -q "ms first paint$" "$T/wide/timing.log" && grep -q "ms minion status --json (exit 0)$" "$T/wide/timing.log" && grep -qE "ms refresh \(cached\): 2 minion calls, [0-9]+ task\(s\)$" "$T/wide/timing.log" && grep -qE "ms tasks shown: [0-9]+ task\(s\)$" "$T/wide/timing.log"'
tmux kill-session -t tuiwide
# status --json --cached (the TUI's first look) never waits on coder ssh: a Coder
# worker's live state comes from the cache however old, or is unknown.
mkdir -p "$T/far/home/tasks/r1" "$T/far/bin" "$T/far/home/state"; echo "far coder:wsx" > "$T/far/home/hosts.conf"
printf 'id=r1\nkind=ship\nhost=far\nstate=working\nmode=headless\ntask_dir=/nowhere/r1\n' > "$T/far/home/tasks/r1/meta"
printf '#!/bin/sh\necho "$*" >> "%s"\necho "r1 - 2"\n' "$T/far/coder.calls" > "$T/far/bin/coder"; chmod +x "$T/far/bin/coder"
FAR() { MINION_HOME="$T/far/home" PATH="$T/far/bin:$PATH" MINION_TUI_TIMING="$T/far/timing.log" "$M" status --json "$@"; }
check "status --json --cached skips coder ssh and leaves the live state unknown" '[ "$(FAR --cached | jq -c ".[0] | [.take, .queued]")" = "[\"\",null]" ] && [ ! -e "$T/far/coder.calls" ]'
check "status --json asks the Coder host and caches its answer" '[ "$(FAR | jq -c ".[0].queued")" = 2 ] && [ "$(grep -c . "$T/far/coder.calls")" = 1 ] && [ -s "$T/far/home/state/live.far" ]'
printf 'at 1\nr1 - 5\n' > "$T/far/home/state/live.far"
check "status --json --cached uses a stale cache rather than connecting" '[ "$(FAR --cached | jq -c ".[0].queued")" = 5 ] && [ "$(grep -c . "$T/far/coder.calls")" = 1 ]'
check "status --json rejects unknown options" '! FAR --nope 2>/dev/null'
check "MINION_TUI_TIMING logs each host's live-state lookup and status --json" 'grep -q "ms task_live far: 1 task(s) via no usable cache$" "$T/far/timing.log" && grep -q "ms task_live far: 1 task(s) via coder ssh$" "$T/far/timing.log" && grep -q "ms status --json --cached: 1 task(s)$" "$T/far/timing.log"'
# m: write a message in $EDITOR (a script that adds a line, or fails) and send it
printf '#!/bin/sh\n[ -e "%s" ] && exit 1\nfind "$1" -perm 600 > "%s"\necho "steer from the tui" >> "$1"\n' "$T/editor.fail" "$T/editor.perm" > "$T/editor.sh"; chmod +x "$T/editor.sh"
tmux new-session -d -s tuimsg -x 120 -y 30 "env -u VISUAL EDITOR=$(printf '%q' "$T/editor.sh") $(printf '%q ' "$M") tui"
wait_for 10 'tmux capture-pane -p -t tuimsg 2>/dev/null | grep -q "^minion · .* task(s), "'
check "tui footer lists m message" 'tmux capture-pane -p -t tuimsg | grep -q "m message"'
tmux send-keys -t tuimsg m
wait_for 10 'grep -q "^tui: steer from the tui$" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "tui m sends to the supervisor, tagged tui:, without the comments" 'grep -q "^tui: steer from the tui$" "$MINION_HOME/sup-received.log" && ! grep -q "^# Message to supervisor" "$MINION_HOME/sup-received.log"'
wait_for 5 'tmux capture-pane -p -t tuimsg | grep -q "sent to supervisor"'
check "tui m shows the answer and deletes the 0600 temp file" 'tmux capture-pane -p -t tuimsg | grep -q "sent to supervisor" && [ -s "$T/editor.perm" ] && [ ! -e "$(cat "$T/editor.perm")" ]'
touch "$T/editor.fail"; N=$(grep -c "^tui:" "$MINION_HOME/sup-received.log")
tmux send-keys -t tuimsg m
wait_for 5 'tmux capture-pane -p -t tuimsg | grep -q "cancelled"'
check "tui m cancels when the editor fails" 'tmux capture-pane -p -t tuimsg | grep -q "cancelled" && sleep 1 && [ "$(grep -c "^tui:" "$MINION_HOME/sup-received.log")" = "$N" ]'
tmux send-keys -t tuimsg q
wait_for 10 '! tmux has-session -t tuimsg 2>/dev/null'

# closing a worker from the web page: POST /api/close runs minion done, --discard only when asked
CL() { curl -s -o "$T/close.out" -w "%{http_code}" -b "$T/jar" -H "Content-Type: application/json" -d "$1" "$W/api/close"; }
check "web close needs the sign-in cookie" '[ "$(curl -s -o /dev/null -w "%{http_code}" -H "Content-Type: application/json" -d "{\"id\":\"t3\"}" "$W/api/close")" = 401 ]'
check "web close rejects a foreign origin" '[ "$(curl -s -o /dev/null -w "%{http_code}" -b "$T/jar" -H "Origin: http://evil.test" -d "{\"id\":\"t3\"}" "$W/api/close")" = 403 ]'
check "web close is POST only" '[ "$(curl -s -o /dev/null -w "%{http_code}" -b "$T/jar" "$W/api/close")" = 404 ]'
check "web close refuses the supervisor and bad requests" '[ "$(CL "{\"id\":\"supervisor\"}")" = 400 ] && [ "$(CL "{\"id\":\"../x\"}")" = 400 ] && [ "$(CL "{\"id\":\"t3\",\"discard\":\"yes\"}")" = 400 ] && [ "$(CL "[]")" = 400 ] && [ -d "$MINION_HOME/host/worktrees/t3" ]'
check "web close of a worker with unlanded work is refused with the reason" '[ "$(CL "{\"id\":\"t3\"}")" = 409 ] && jq -e ".refused == true and .ok == false and (.message | test(\"commit.s. on .* not\"))" "$T/close.out" >/dev/null && [ -d "$MINION_HOME/host/worktrees/t3" ] && tmux has-session -t minion-t3'
check "web close with discard closes it" '[ "$(CL "{\"id\":\"t3\",\"discard\":true}")" = 200 ] && jq -e ".ok == true and .message == \"cleaned up t3\"" "$T/close.out" >/dev/null && [ ! -d "$MINION_HOME/host/worktrees/t3" ] && ! tmux has-session -t minion-t3 2>/dev/null && grep -qx state=closed "$MINION_HOME/tasks/t3/meta"'
check "web and tui read minion done the same" 'MINION_BIN=x WEB_TOKEN_FILE=/dev/null python3 -I -c "
import sys; sys.path.insert(0, sys.argv[1]); sys.path.insert(0, sys.argv[2]); import server, tui
cases = [(0, \"cleaned up a\n\", \"\"), (1, \"\", \"minion: not cleaning up a: x (y) (use --discard only if that work should be thrown away)\"), (1, \"\", \"minion: cleanup of a failed: z\"), (1, \"\", \"\")]
assert all(server.close_result(*c) == tui.close_result(*c) for c in cases)
" "$ROOT/web" "$ROOT/tui"'
curl -s -b "$T/jar" "$W/" > "$T/page.html"
check "the web page marks take-overs with a pill in the list and the header: filled when taken over, outlined when pending or on hold, with the waiting count" 'grep -q "t.summary || \"\", takeBadge(t))));" "$T/page.html" && grep -q "p.title.replaceChildren(selected, stateBadge(t), takeBadge(t));" "$T/page.html" && grep -q "live: { text: \"✋ TAKEN OVER\"" "$T/page.html" && grep -q "\.takeover\.live { background:var(--take); color:var(--bg); }" "$T/page.html" && grep -q "\.takeover\.pending, \.takeover\.editing { color:var(--take); border-style:dashed;" "$T/page.html" && grep -q "· ✉ \${t.queued}" "$T/page.html" && [ "$(grep -c -- "--take:" "$T/page.html")" = 2 ] && ! grep -q "taken over\" : \"\"" "$T/page.html"'
check "the web page has Close worker, confirmed, and Discard and close, which needs the id typed" 'grep -q "textContent: \"Close worker\"" "$T/page.html" && grep -q "confirm(\`Close \${id}? This stops the worker and removes its worktree.\`)" "$T/page.html" && grep -q "textContent: \"Discard and close…\"" "$T/page.html" && grep -q "typed.trim() !== id" "$T/page.html" && grep -q "if (!isSup) {" "$T/page.html"'
# closing a worker from the terminal UI: x, y; refused; the id typed out discards
tmux new-session -d -s tuiclose -x 160 -y 30 "$(printf '%q ' "$M") tui"
wait_for 10 'tmux capture-pane -p -t tuiclose 2>/dev/null | grep -q "^minion · .* task(s), "'
check "tui footer lists x close" 'tmux capture-pane -p -t tuiclose | grep -q "x close"'
tmux send-keys -t tuiclose x
wait_for 5 'tmux capture-pane -p -t tuiclose | grep -q "the supervisor can.t be closed"'
check "tui x on the supervisor says it can't be closed" 'tmux capture-pane -p -t tuiclose | grep -q "the supervisor can.t be closed"'
tmux send-keys -t tuiclose Down
wait_for 10 'tmux capture-pane -p -t tuiclose | grep -q "│ State: "'
tmux send-keys -t tuiclose x
wait_for 5 'tmux capture-pane -p -t tuiclose | grep -q "Close t5? This stops the worker and removes its worktree. \[y/N\]"'
check "tui x asks before closing" 'tmux capture-pane -p -t tuiclose | grep -q "Close t5? This stops the worker and removes its worktree. \[y/N\]"'
tmux send-keys -t tuiclose n
sleep 1
check "tui any other key cancels the close" '! tmux capture-pane -p -t tuiclose | grep -q "Close t5?" && [ -d "$MINION_HOME/host/worktrees/t5" ]'
tmux send-keys -t tuiclose x; wait_for 5 'tmux capture-pane -p -t tuiclose | grep -q "Close t5?"'; tmux send-keys -t tuiclose y
wait_for 15 'tmux capture-pane -p -t tuiclose | grep -q "Not closed: .*type t5 and press Enter"'
check "tui shows why minion done refused and asks for the id" 'tmux capture-pane -p -t tuiclose | grep -q "Not closed: .*commit.*type t5 and press Enter" && [ -d "$MINION_HOME/host/worktrees/t5" ]'
tmux send-keys -t tuiclose t 4 Enter
wait_for 5 'tmux capture-pane -p -t tuiclose | grep -q "cancelled: t5 is still open"'
check "tui a wrong id discards nothing" 'tmux capture-pane -p -t tuiclose | grep -q "cancelled: t5 is still open" && [ -d "$MINION_HOME/host/worktrees/t5" ]'
tmux send-keys -t tuiclose x; wait_for 5 'tmux capture-pane -p -t tuiclose | grep -q "Close t5?"'; tmux send-keys -t tuiclose y
wait_for 15 'tmux capture-pane -p -t tuiclose | grep -q "type t5 and press Enter"'
tmux send-keys -t tuiclose t 5 Enter
wait_for 15 'tmux capture-pane -p -t tuiclose | grep -q "cleaned up t5"'
check "tui typing the id discards and closes the worker" 'tmux capture-pane -p -t tuiclose | grep -q "cleaned up t5" && [ ! -d "$MINION_HOME/host/worktrees/t5" ] && grep -qx state=closed "$MINION_HOME/tasks/t5/meta"'
tmux send-keys -t tuiclose q
wait_for 10 '! tmux has-session -t tuiclose 2>/dev/null'

# headless workers: one turn per message, take-over, restart mid-turn
H="script:$ROOT/tests/fake-headless.sh"; HS() { sed -n "s/^state=//p" "$MINION_HOME/tasks/$1/meta"; }
"$M" spawn h1 --kind ship --project demo --mode headless --agent "$H" --task "Make it blue" >/dev/null
wait_for 15 '[ "$(HS h1)" = needs-decision ]'
check "an agent flag records no model when the config's is for another agent" 'grep -qx agent_from=flag "$MINION_HOME/tasks/h1/meta" && grep -qx model_from=default "$MINION_HOME/tasks/h1/meta" && grep -qx model= "$MINION_HOME/tasks/h1/meta"'
check "headless first turn ran with the headless brief" '[ "$(HS h1)" = needs-decision ] && grep -q "^# Messages" "$MINION_HOME/tasks/h1/brief.md"'
check "the headless brief says never to end a turn waiting on a background job" 'grep -q "^You are headless: each message is one turn. Never end a turn waiting on a background job, Monitor or notification; nothing will wake you. Run long commands in the foreground with a timeout" "$MINION_HOME/tasks/h1/brief.md" && ! grep -q "You are headless" "$MINION_HOME/tasks/t1/brief.md"'
check "headless pane is a live view of the turns" '"$M" peek h1 30 | grep -q "turn 1"'
check "attach --print offers take-over" '"$M" attach h1 --print | grep -q "minion take h1"'
"$M" send h1 "blue" >/dev/null
wait_for 15 'grep -q "\[h1\] done: answer was blue" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "a message runs the next turn" 'grep -q "\[h1\] done: answer was blue" "$MINION_HOME/sup-received.log"'
check "delivered messages are acknowledged" '[ -z "$(ls "$MINION_HOME/host/tasks/h1/inbox/"*.msg 2>/dev/null)" ]'
"$M" send h1 "silent" >/dev/null; "$M" status > "$T/revive.status"
check "a message to a finished worker marks it working again" 'grep -qE "^h1 .* working +[0-9]+m" "$T/revive.status" && grep -A1 "done: answer was blue" "$MINION_HOME/host/tasks/h1/status" | grep -q "working: new message after done"'
wait_for 15 'grep -q "\[h1\] paused: turn ended without a status report" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "a turn that ends while still working is flagged" 'grep -q "\[h1\] paused: turn ended without a status report. Last reply: .*stopped without reporting" "$MINION_HOME/sup-received.log"'
"$M" take h1 --print > "$T/take.out" 2>&1
check "take switches to an interactive session" 'grep -q "tmux attach -t=minion-h1$" "$T/take.out" && "$M" peek h1 10 | grep -q "fake interactive session"'
"$M" send h1 "green" > "$T/send.taken"; sleep 3
check "messages wait while taken over" '[ -n "$(ls "$MINION_HOME/host/tasks/h1/inbox/"*.msg 2>/dev/null)" ]'
check "send to a taken-over worker says it is queued and until when" 'grep -q "^queued for h1: it is taken over, so 1 message waits in its inbox until the user exits its session (/exit or Ctrl-D in the agent) or runs: minion release h1$" "$T/send.taken"'
H1T="$MINION_HOME/host/tasks/h1"
"$M" status > "$T/status.taken"; "$M" status h1 > "$T/status1.taken"; "$M" status --json > "$T/status.taken.json"
check "status lists a taken-over worker as taken over, with its waiting messages" 'grep -qE "^h1 .* taken-over +1 " "$T/status.taken" && head -n 1 "$T/status.taken" | grep -q "MODE *MSGS"'
check "status <id> says taken-over, the count, and how the take-over ends" 'grep -qx mode=taken-over "$T/status1.taken" && grep -qx queued=1 "$T/status1.taken" && grep -q "^--- taken over: .*minion release h1$" "$T/status1.taken" && grep -qx mode=headless "$MINION_HOME/tasks/h1/meta"'
check "status --json gives take and queued" '[ "$(jq -r ".[] | select(.id == \"h1\") | \"\(.take) \(.queued) \(.mode)\"" "$T/status.taken.json")" = "live 1 headless" ]'
echo idle > "$H1T/hl.turn"
check "a live take-over session counts as taken over whatever hl.turn says" '"$M" status h1 | grep -qx mode=taken-over'
echo interactive > "$H1T/hl.turn"
check "the take-over session's status line says how to end it" 'tmux show-options -t minion-h1 status-right | grep -q "TAKEN OVER · end it: /exit or Ctrl-D (or minion release h1) · Ctrl-b d detaches, still taken over"'
"$M" take h1 --print > "$T/retake.out" 2>&1
check "take on a worker already taken over goes back in without asking again" 'grep -q "h1 is already taken over; reattaching" "$T/retake.out" && grep -q "Detaching (Ctrl-b d) does not end it" "$T/retake.out" && grep -q "tmux attach -t=minion-h1$" "$T/retake.out" && [ ! -e "$H1T/takeover" ]'
tmux send-keys -t minion-h1 Enter
wait_for 15 'grep -q "\[h1\] done: answer was green" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "handing back delivers the waiting messages" 'grep -q "\[h1\] done: answer was green" "$MINION_HOME/sup-received.log"'
wait_for 10 '[ "$(cat "$H1T/hl.turn")" = idle ]'
check "after hand-back status says headless again and the status line hint is gone" '"$M" status h1 | grep -qx mode=headless && "$M" status h1 | grep -qx queued=0 && ! tmux show-options -t minion-h1 status-right 2>/dev/null | grep -q "TAKEN OVER"'
check "send to a headless worker that is not taken over just says sent" '[ "$("$M" send h1 "x")" = "sent to h1" ]'
wait_for 10 '[ -z "$(ls "$H1T/inbox/"*.msg 2>/dev/null)" ] && [ "$(cat "$H1T/hl.turn")" = idle ]'
"$M" send h1 "sleep" >/dev/null
wait_for 10 '[ "$(cat "$MINION_HOME/host/tasks/h1/hl.turn")" = running ]'
"$M" take h1 --now --print >/dev/null 2>&1
check "take --now stops the running turn" '"$M" peek h1 10 | grep -q "fake interactive session" && ! grep -q "done: slept" "$MINION_HOME/host/tasks/h1/status"'
"$M" send h1 "after release" >/dev/null
"$M" release h1 > "$T/release.out" 2>&1
check "release hands a taken-over worker back" 'grep -q "back in headless mode" "$T/release.out" && [ ! -e "$MINION_HOME/host/tasks/h1/hl.takepid" ]'
wait_for 15 'grep -q "done: answer was after release" "$MINION_HOME/host/tasks/h1/status"'
check "messages that waited run after a release" 'grep -q "done: answer was after release" "$MINION_HOME/host/tasks/h1/status"'
wait_for 10 '[ "$(cat "$MINION_HOME/host/tasks/h1/hl.turn")" = idle ]'
check "release of a worker that is not taken over says so" '"$M" release h1 | grep -q "not taken over"'
check "release refuses an interactive worker" '! "$M" release t1 2>/dev/null'
"$M" send h1 "sleep" >/dev/null
wait_for 10 '[ "$(cat "$MINION_HOME/host/tasks/h1/hl.turn")" = running ]'
touch "$MINION_HOME/host/tasks/h1/takeover"   # what `minion take` does while it waits for the turn
check "status shows a take-over still waiting for the turn" '"$M" status h1 | grep -qx mode=take-pending && "$M" status | grep -qE "^h1 .* take-pending "'
check "release cancels a take-over still waiting for the turn" '"$M" release h1 | grep -q "cancelled the pending take-over" && [ ! -e "$MINION_HOME/host/tasks/h1/takeover" ]'
wait_for 10 '[ "$(cat "$MINION_HOME/host/tasks/h1/hl.turn")" = running ]'
tmux kill-session -t minion-h1
wait_for 20 'grep -q "working: resumed after restart" "$MINION_HOME/host/tasks/h1/status"'
check "a turn cut off by a restart is resumed" 'grep -q "working: resumed after restart" "$MINION_HOME/host/tasks/h1/status"'

# following a headless worker's output: terminal, JSON, and the web page's stream
wait_for 10 '[ "$(cat "$MINION_HOME/host/tasks/h1/hl.turn" 2>/dev/null)" = idle ]'
"$M" tail h1 --no-follow --all > "$T/tail.txt"
check "tail shows turns, the messages that started them, and replies" 'grep -q "── turn 2 ·" "$T/tail.txt" && grep -q "^→ \[minion message\] 1 new message(s) for you.*--- message .* --- blue" "$T/tail.txt"'
check "tail shows take-over and hand-back" 'grep -q "── taken over at" "$T/tail.txt" && grep -q "── handed back at" "$T/tail.txt"'
check "tail -n limits history" '[ "$("$M" tail h1 --no-follow -n 2 | grep -c .)" -le 4 ]'
check "tail --json gives one event per line" '"$M" tail h1 --no-follow --all --json | jq -se "length > 3 and all(.[]; has(\"k\"))" >/dev/null'
"$M" tail h1 > "$T/tail.live" 2>&1 & TAILPID=$!
sleep 1; "$M" send h1 "followed" >/dev/null
wait_for 15 'grep -q "followed" "$T/tail.live"'
check "tail follows new turns live" 'grep -q "→ .*followed" "$T/tail.live"'
kill $TAILPID 2>/dev/null; wait $TAILPID 2>/dev/null
H1T="$MINION_HOME/host/tasks/h1/transcript.jsonl"; pkill -f "$H1T"   # the follow that killing minion tail leaves behind
# the terminal UI shows a worker's output in less, following, and q stops the follow
tmux new-session -d -s tuiless -x 120 -y 30 "$(printf '%q ' "$M") tui"
wait_for 10 'tmux capture-pane -p -t tuiless 2>/dev/null | grep -q "^minion · .* task(s), "'
N=$("$M" status --json | jq 'map(.id) | index("h1")'); for _ in $(seq 0 "$N"); do tmux send-keys -t tuiless j; done
wait_for 10 'tmux capture-pane -p -t tuiless | grep -q "Mode: *headless"'
tmux send-keys -t tuiless Enter
wait_for 15 'tmux capture-pane -p -t tuiless | grep -qE "Waiting for data|h1 · F follow"'   # less +F shows its waiting line, not the -P prompt
check "tui Enter on a worker follows its output in less" 'tmux capture-pane -p -t tuiless | grep -q "followed" && pgrep -f "$H1T" >/dev/null'
tmux send-keys -t tuiless C-c; sleep 0.5; tmux send-keys -t tuiless q
wait_for 10 'tmux capture-pane -p -t tuiless | grep -q "^ supervisor"'
wait_for 5 '! pgrep -f "$H1T" >/dev/null'
check "tui Ctrl-C and q in less come back and stop the tail" 'tmux capture-pane -p -t tuiless | grep -q "Mode: *headless" && ! pgrep -f "$H1T" >/dev/null'
tmux send-keys -t tuiless q
wait_for 10 '! tmux has-session -t tuiless 2>/dev/null'
curl -s -N --max-time 4 -b "$T/jar" "$W/api/task/h1/stream" > "$T/sse" 2>/dev/null
check "the web page streams the transcript" 'grep -q "^data: {\"k\":\"turn\"" "$T/sse" && grep -q "followed" "$T/sse"'
check "the transcript stream needs the sign-in cookie" '[ "$(curl -s -o /dev/null -w "%{http_code}" --max-time 4 "$W/api/task/h1/stream")" = 401 ]'
check "the page can skip the screen" 'curl -s -b "$T/jar" "$W/api/task/h1?screen=0" | jq -e "has(\"screen\") | not" >/dev/null'

# minion edit: hold a headless worker, a shell in its worktree, the changes sent as steering
H1D="$MINION_HOME/host/tasks/h1"; H1W="$MINION_HOME/host/worktrees/h1"
wait_for 10 '[ "$(cat "$H1D/hl.turn" 2>/dev/null)" = idle ]'
printf 'one\ntwo\n' > "$H1W/notes.txt"; git -C "$H1W" add notes.txt; git -C "$H1W" commit -q -m "worker's notes"
cat > "$T/editshell" <<EOF
#!/bin/sh
# A fake login shell: edits one file, adds one, then waits for the test to let it exit.
printf '%s %s %s\n' "\$PWD" "\$MINION_EDIT" "\$1" > "$T/edit.shell"
printf 'one\nTWO\n' > notes.txt; echo "brand new" > new.txt
i=0; while [ ! -f "$T/edit.go" ] && [ \$i -lt 120 ]; do sleep 0.25; i=\$((i + 1)); done
exit 3
EOF
printf '#!/bin/sh\nexit 0\n' > "$T/noshell"
printf '#!/bin/sh\nyes xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx | head -n 1500 > big.txt\n' > "$T/bigshell"
chmod +x "$T/editshell" "$T/noshell" "$T/bigshell"
ls "$H1D/inbox/handled" > "$T/handled.before"
tmux new-session -d -s edit1 -x 150 -y 40 "env MINION_HOME=$(printf %q "$MINION_HOME") SHELL=$(printf %q "$T/editshell") $(printf %q "$M") edit h1; echo EDIT-EXIT=\$?; sleep 600"
wait_for 15 '[ -f "$T/edit.shell" ]'
check "edit opens the shell in the worktree, as a login shell, with MINION_EDIT" '[ "$(cat "$T/edit.shell")" = "$(cd "$H1W" && pwd -P) h1 -l" ] || [ "$(cat "$T/edit.shell")" = "$H1W h1 -l" ]'
check "edit holds the worker while the shell runs" '[ -f "$H1D/editing" ] && [ "$(cat "$H1D/hl.turn")" = editing ] && tmux capture-pane -p -t edit1 | grep -q "h1 is on hold. Exit the shell"'
"$M" send h1 "during edit" >/dev/null; sleep 3
check "messages wait while the worker is held" '[ -n "$(ls "$H1D/inbox/"*.msg 2>/dev/null)" ] && [ "$(cat "$H1D/hl.turn")" = editing ]'
touch "$T/edit.go"
wait_for 15 'tmux capture-pane -p -t edit1 | grep -q "Note for h1 (optional, Enter to skip):"'
check "edit says it is checking, then sending, the changes as soon as the shell closes" 'tmux capture-pane -p -t edit1 | grep -A1 "^Checking h1.s worktree for changes…$" | grep -q "^Sending edit changes to h1…$"'
check "edit shows the stat before asking for a note" 'tmux capture-pane -p -t edit1 | grep -q "2 files changed, 2 insertions(+), 1 deletion(-)"'
tmux send-keys -t edit1 "keep the new file" Enter
wait_for 15 'tmux capture-pane -p -t edit1 | grep -q "EDIT-EXIT=0"'
tmux capture-pane -p -J -S -300 -t edit1 > "$T/edit.screen"
check "edit shows the message it sends, framed, with the note and the diff, then that it was sent" 'grep -q "^── Message to h1 ──" "$T/edit.screen" && grep -q "^── End of message ──" "$T/edit.screen" && sed -n "/^── Message to h1/,/^── End of message/p" "$T/edit.screen" > "$T/edit.shown" && grep -q "^Note from the user: keep the new file$" "$T/edit.shown" && grep -q "^+TWO$" "$T/edit.shown" && grep -q "^Diff (base tree" "$T/edit.shown" && [ "$(sed -n "/^── End of message/,\$p" "$T/edit.screen" | grep -c "^Sent to h1; it gets this as its next turn.$")" = 1 ]'
wait_for 15 '[ -z "$(ls "$H1D/inbox/"*.msg 2>/dev/null)" ] && [ "$(cat "$H1D/hl.turn")" = idle ]'
EM=$(grep -l "minion edit" "$H1D/inbox/handled/"*.msg 2>/dev/null | head -n 1)
check "edit sends one message with the note, the stat and the diff of both files" '[ -n "$EM" ] && [ "$(grep -l "minion edit" "$H1D/inbox/handled/"*.msg | wc -l | tr -d " ")" = 1 ] && grep -q "^Note from the user: keep the new file$" "$EM" && grep -q "2 files changed" "$EM" && grep -q "^+TWO$" "$EM" && grep -q "^+brand new$" "$EM" && grep -q "^Diff (base tree [0-9a-f]*, after tree [0-9a-f]*):$" "$EM"'
check "edit ends the hold and leaves no temporary files" '[ ! -e "$H1D/editing" ] && [ ! -e "$H1D/edit.base" ] && [ ! -e "$H1D/edit.index" ] && [ "$(cat "$H1D/hl.turn")" = idle ]'
check "edits stay uncommitted and the real index is untouched" '[ "$(git -C "$H1W" status --porcelain | tr "\n" " ")" = " M notes.txt ?? new.txt " ]'
jq -c 'select(.k == "turn")' "$H1D/transcript.jsonl" 2>/dev/null | tail -n 1 | jq -r .prompt > "$T/edit.turn"
check "messages that waited run in one turn with the edit" 'grep -q "2 new message(s)" "$T/edit.turn" && grep -q "^during edit$" "$T/edit.turn" && grep -q "minion edit" "$T/edit.turn"'
tmux kill-session -t edit1
git -C "$H1W" add -A; git -C "$H1W" commit -q -m "the worker keeps the edits"
ls "$H1D/inbox/handled" > "$T/handled.before"
SHELL="$T/noshell" "$M" edit h1 < /dev/null > "$T/edit.none" 2>&1
check "an edit with no changes sends nothing and shows no sending line or message" 'grep -q "^No changes; nothing sent to h1.$" "$T/edit.none" && ! grep -q "Sending" "$T/edit.none" && ! grep -q "Message to h1" "$T/edit.none" && [ "$(ls "$H1D/inbox/handled")" = "$(cat "$T/handled.before")" ] && [ -z "$(ls "$H1D/inbox/"*.msg 2>/dev/null)" ] && [ ! -e "$H1D/editing" ]'
# On a terminal too: no changes means no note prompt, nothing sent, and the hold ends
tmux new-session -d -s edit0 -x 150 -y 40 "env MINION_HOME=$(printf %q "$MINION_HOME") SHELL=$(printf %q "$T/noshell") $(printf %q "$M") edit h1; echo EDIT-EXIT=\$?; sleep 600"
wait_for 15 'tmux capture-pane -p -t edit0 | grep -q "EDIT-EXIT="'
tmux capture-pane -p -J -S -100 -t edit0 > "$T/edit.none.tty"
check "an edit with no changes on a terminal asks for no note and sends nothing" 'grep -q "^No changes; nothing sent to h1.$" "$T/edit.none.tty" && grep -q "^EDIT-EXIT=0$" "$T/edit.none.tty" && ! grep -q "Note for h1" "$T/edit.none.tty" && ! grep -q "Sending" "$T/edit.none.tty" && ! grep -q "Message to h1" "$T/edit.none.tty" && [ "$(ls "$H1D/inbox/handled")" = "$(cat "$T/handled.before")" ] && [ -z "$(ls "$H1D/inbox/"*.msg 2>/dev/null)" ] && [ ! -e "$H1D/editing" ]'
tmux kill-session -t edit0
sh -c 'exit 0' & wait $!; DEAD=$!
echo "$(hostname) $DEAD" > "$H1D/editing"
SHELL="$T/bigshell" "$M" edit h1 < /dev/null > "$T/edit.big" 2>&1
BM=$(ls "$H1D/inbox/"*.msg "$H1D/inbox/handled/"*.msg 2>/dev/null | xargs grep -l "minion edit" | xargs ls -t | head -n 1)
check "edit picks up a hold whose minion edit is gone" 'grep -q "picking up your earlier edit of h1" "$T/edit.big" && [ ! -e "$H1D/editing" ]'
check "a diff over 40 KB sends the stat and how to see the diff" 'grep -q "big.txt" "$BM" && grep -q "^The full diff is over 40 KB; see it in your worktree with: git diff [0-9a-f]* [0-9a-f]*$" "$BM" && ! grep -q "^Diff (base tree" "$BM"'
check "the big edit shows its message too, the 40 KB line instead of the diff" 'grep -q "^── Message to h1 ──" "$T/edit.big" && grep -q "^The full diff is over 40 KB" "$T/edit.big" && grep -q "^Sent to h1; it gets this as its next turn.$" "$T/edit.big"'
wait_for 15 '[ -z "$(ls "$H1D/inbox/"*.msg 2>/dev/null)" ] && [ "$(cat "$H1D/hl.turn")" = idle ]'
# A delivery that fails (the inbox can't be written) says so after the message, and still ends the hold
printf '#!/bin/sh\necho lost > lost.txt; chmod 555 "%s"\n' "$H1D/inbox" > "$T/failshell"; chmod +x "$T/failshell"
SHELL="$T/failshell" "$M" edit h1 < /dev/null > "$T/edit.fail" 2>&1; echo "rc=$?" >> "$T/edit.fail"
chmod 755 "$H1D/inbox"
check "a failed delivery says the message was not delivered, and ends the hold" 'grep -q "^── Message to h1 ──" "$T/edit.fail" && grep -q "^minion: not delivered to h1; your edits are still in its worktree, uncommitted. Tell it about them with: minion send h1$" "$T/edit.fail" && ! grep -q "^Sent to h1" "$T/edit.fail" && grep -q "^rc=1$" "$T/edit.fail" && [ ! -e "$H1D/editing" ]'
rm -f "$H1W/lost.txt"
wait_for 10 '[ "$(cat "$H1D/hl.turn")" = idle ]'
touch "$H1D/editing"
check "edit refuses a worker already being edited" '"$M" edit h1 2>&1 </dev/null | grep -q "h1 is already being edited; if that session is gone, run minion release h1"'
check "release clears a leftover edit hold" '"$M" release h1 | grep -q "released the edit hold on h1; waiting messages run next." && [ ! -e "$H1D/editing" ]'
check "edit refuses interactive workers" '"$M" edit t1 2>&1 </dev/null | grep -q "t1 runs interactively; talk to it with: minion attach t1 --write"'
fake_task() {  # <id> <kind>: a headless task record with a task folder and worktree, no runner (archived, so the watcher leaves it alone)
  mkdir -p "$MINION_HOME/tasks/$1" "$T/$1.t" "$T/$1.w"
  printf 'id=%s\nkind=%s\nproject=demo\nhost=local\nmode=headless\nstate=closed\narchived=1\ncreated=1\ntask_dir=%s\nworktree=%s\n' "$1" "$2" "$T/$1.t" "$T/$1.w" > "$MINION_HOME/tasks/$1/meta"
}
fake_task er1 review; fake_task es1 ship
check "edit refuses reviews" '"$M" edit er1 2>&1 </dev/null | grep -q "review tasks keep the PR head read-only; nothing to edit"'
check "edit refuses a worker that is not running" '"$M" edit es1 2>&1 </dev/null | grep -q "es1 is not running (minion resume es1)"'
tmux new-session -d -s minion-es1 "sleep 600"
echo interactive > "$T/es1.t/hl.turn"
check "edit refuses a taken-over worker" '"$M" edit es1 2>&1 </dev/null | grep -q "es1 is taken over; exit it or run minion release es1 first"'
echo idle > "$T/es1.t/hl.turn"; touch "$T/es1.t/takeover"
check "edit refuses a worker with a take-over pending" '"$M" edit es1 2>&1 </dev/null | grep -q "es1 is taken over"'
rm -f "$T/es1.t/takeover"; rmdir "$T/es1.w"
check "edit refuses a missing worktree" '"$M" edit es1 2>&1 </dev/null | grep -q "es1.s worktree $T/es1.w is gone"'
mkdir "$T/es1.w"
check "edit notices a runner that predates it" '"$M" edit es1 2>&1 </dev/null | grep -q "es1.s runner predates minion edit; restart it with: minion resume es1"'
check "refusals leave no hold behind" '[ ! -e "$T/es1.t/editing" ] && [ ! -e "$T/er1.t/editing" ] && [ ! -e "$H1D/editing" ]'
tmux kill-session -t minion-es1; rm -rf "$MINION_HOME/tasks/er1" "$MINION_HOME/tasks/es1"
# On a Coder host, edit says it is connecting before its first remote call (a stand-in
# coder that logs and fails, so the real one never reaches a workspace)
mkdir -p "$T/ebin"; printf '#!/bin/sh\necho call >> "%s"\nexit 1\n' "$T/edit.coder" > "$T/ebin/coder"; chmod +x "$T/ebin/coder"
"$M" host add ebox coder:ews >/dev/null
fake_task ec1 ship; sed -i.bak 's/^host=local$/host=ebox/' "$MINION_HOME/tasks/ec1/meta"
PATH="$T/ebin:$PATH" "$M" edit ec1 < /dev/null > "$T/edit.coderout" 2>&1
check "edit on a Coder worker says it is connecting, once, before reaching the host" '[ "$(sed -n 1p "$T/edit.coderout")" = "Connecting to ☁️ ebox (Coder workspace ews)…" ] && [ "$(grep -c Connecting "$T/edit.coderout")" = 1 ] && [ -s "$T/edit.coder" ]'
check "edit on a local worker says nothing about connecting" '! grep -q Connecting "$T/edit.none" && ! grep -q Connecting "$T/edit.big"'
rm -rf "$MINION_HOME/tasks/ec1"; "$M" host remove ebox >/dev/null

# prune: evidence decides what is finished, and unlanded work is never deleted
"$M" done h1 --discard >/dev/null
mkdir -p "$T/bin"; printf '#!/bin/sh\ncat "%s/ghstate"\n' "$T" > "$T/bin/gh"; chmod +x "$T/bin/gh"
P() { PATH="$T/bin:$PATH" "$M" prune "$@" 2>&1; }
idle() { [ "$(HS "$1")" = "$2" ] && [ "$(cat "$MINION_HOME/host/tasks/$1/hl.turn" 2>/dev/null)" = idle ]; }
CL="$MINION_HOME/host/projects/demo"
"$M" spawn p1 --kind ship --project demo --mode headless --agent "$H" --task "a" >/dev/null
"$M" spawn p2 --kind ship --project demo --mode headless --agent "$H" --task "b" >/dev/null
wait_for 15 'idle p1 needs-decision && idle p2 needs-decision'
check "prune keeps live tasks" 'P | grep -q "p1 .*keep: still needs-decision"'
"$M" send p1 push >/dev/null; "$M" send p2 blue >/dev/null
wait_for 15 'idle p1 done && idle p2 done'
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
wait_for 15 'idle s1 done && [ -s "$MINION_HOME/host/tasks/s1/report.md" ]'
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

# reopen: bring back a task closed with minion done, resuming the same conversation
"$M" spawn ro1 --kind research --project demo --mode headless --agent "$H" --task "r" >/dev/null
wait_for 15 'idle ro1 needs-decision'
"$M" send ro1 report >/dev/null
wait_for 15 'idle ro1 done && [ -s "$MINION_HOME/host/tasks/ro1/report.md" ]'
check "reopen refuses a task that is not closed" '"$M" reopen ro1 2>&1 | grep -q "ro1 is not closed; nothing to reopen"'
"$M" done ro1 >/dev/null
"$M" reopen ro1 > "$T/reopen.1" 2>&1
check "reopen recreates a research task's worktree at the same path, from the base once its branch is gone" 'grep -q "reopened ro1: worktree from a new branch minion/ro1 from origin/main" "$T/reopen.1" && [ "$(git -C "$MINION_HOME/host/worktrees/ro1" rev-parse --abbrev-ref HEAD)" = minion/ro1 ]'
check "reopen restores the record: open again, in its state from before" '[ "$(sed -n "s/^archived=//p" "$MINION_HOME/tasks/ro1/meta")" = 0 ] && [ "$(sed -n "s/^state=//p" "$MINION_HOME/tasks/ro1/meta")" = done ] && "$M" status | grep -q "^ro1 "'
check "reopen restarts the worker's session and keeps its report" 'tmux has-session -t minion-ro1 && grep -q "Answer: 42" "$MINION_HOME/tasks/ro1/report.md" && [ -s "$MINION_HOME/host/tasks/ro1/report.md" ]'
"$M" send ro1 again >/dev/null
wait_for 15 'grep -q "done: answer was again" "$MINION_HOME/host/tasks/ro1/status" && idle ro1 done'
check "a reopened worker continues the same conversation" 'grep -q "done: answer was again" "$MINION_HOME/host/tasks/ro1/status" && [ "$(grep -c "\"turn\":\"first\"" "$MINION_HOME/host/tasks/ro1/transcript.jsonl")" = 1 ]'
"$M" done ro1 >/dev/null
"$M" spawn ro2 --kind ship --project demo --mode headless --agent "$H" --task "s" >/dev/null
wait_for 15 'idle ro2 needs-decision'
"$M" send ro2 push >/dev/null
wait_for 15 'idle ro2 done'
H2=$(git -C "$MINION_HOME/host/worktrees/ro2" rev-parse HEAD)
"$M" done ro2 >/dev/null
"$M" reopen ro2 > "$T/reopen.2" 2>&1
check "reopen uses the task's branch when it is still here" 'grep -q "reopened ro2: worktree from its branch minion/ro2;" "$T/reopen.2" && [ "$(git -C "$MINION_HOME/host/worktrees/ro2" rev-parse HEAD)" = "$H2" ]'
"$M" done ro2 >/dev/null; git -C "$CL" branch -q -D minion/ro2
"$M" reopen ro2 > "$T/reopen.3" 2>&1
check "reopen takes the branch from the remote when the local one is gone" 'grep -q "reopened ro2: worktree from its branch minion/ro2 from the remote" "$T/reopen.3" && [ "$(git -C "$MINION_HOME/host/worktrees/ro2" rev-parse HEAD)" = "$H2" ]'
"$M" done ro2 >/dev/null
# The watcher may still be finishing a poll of the reopened worker, rewriting its record:
# wait until the record stops changing, so the edits below are not lost.
meta_quiet() { local a; a=$(cksum < "$MINION_HOME/tasks/$1/meta"); sleep 1.5; [ "$(cksum < "$MINION_HOME/tasks/$1/meta")" = "$a" ]; }
wait_for 10 'meta_quiet ro2'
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

# projects can add worktrees from an existing checkout instead of minion's own clone
git clone -q "$T/origin.git" "$T/mycheckout"
"$M" project add mine "file://$T/origin.git" - - clone="$T/mycheckout" >/dev/null
"$M" spawn c1 --kind research --project mine --mode headless --agent "$H" --task "e" >/dev/null
check "clone= adds the worktree from the existing checkout" '[ "$(git -C "$MINION_HOME/host/worktrees/c1" rev-parse --path-format=absolute --git-common-dir)" = "$(cd "$T/mycheckout" && pwd -P)/.git" ] && [ ! -e "$MINION_HOME/host/projects/mine" ]'
check "the task records which checkout it came from" 'grep -q "^clone=$(cd "$T/mycheckout" && pwd -P)$" "$MINION_HOME/tasks/c1/meta"'
check "project remove refuses while an unfinished task uses it" '"$M" project remove mine 2>&1 | grep -q "tasks still on project mine: c1"'
wait_for 15 'idle c1 needs-decision'   # a first turn still running when it is closed can set its state again afterwards
"$M" done c1 --discard >/dev/null
check "a project can be removed and re-added once its tasks are done" '"$M" project remove mine >/dev/null && "$M" project add mine "file://$T/origin.git" >/dev/null && "$M" projects | grep -q "^mine file://$T/origin.git - -$"'
check "cleanup removes the worktree from the existing checkout" '! git -C "$T/mycheckout" worktree list | grep -q worktrees/c1'
mkdir -p "$T/fh"
HOME="$T/fh" "$M" project add tilde "file://$T/origin.git" - - clone="$T/fh/nothere" >/dev/null
check "a clone path under your home is stored as ~/" 'grep -q "^tilde .* clone=~/nothere$" "$MINION_HOME/projects.conf"'
check "spawn refuses when the existing checkout is missing" 'HOME="$T/fh" "$M" spawn c2 --kind research --project tilde --mode headless --agent "$H" --task "f" 2>&1 | grep -q "no git checkout at $T/fh/nothere"'

# doctor: this machine and hosts, with a stand-in for coder that runs "remote" commands locally
mkdir -p "$T/cbin"
cat > "$T/cbin/coder" <<EOF
#!/bin/sh
[ "\$1" = ssh ] || exit 1
ws=\$2; shift 3
[ "\$ws" = down ] && { echo "workspace is stopped" >&2; exit 1; }
mkdir -p "$T/ws-\$ws"; HOME="$T/ws-\$ws" exec sh -c "\$*"
EOF
chmod +x "$T/cbin/coder"
D() { PATH="$T/cbin:$PATH" "$M" doctor "$@" 2>&1; }
sed -i.bak '/^tilde /d' "$MINION_HOME/projects.conf"   # its checkout is missing on purpose (tested above)
"$M" host add ws1 coder:ws1 >/dev/null; "$M" host add off coder:down >/dev/null
"$M" project add remote1 "file://$T/origin.git" ws1 >/dev/null
D local ws1 > "$T/doctor.1"; rc=$?
check "doctor passes for ready hosts" '[ $rc = 0 ] && grep -q "host local is ready" "$T/doctor.1" && grep -q "host ws1 is ready" "$T/doctor.1"'
check "doctor reaches a Coder host and checks it there" 'grep -q "minion folder $T/ws-ws1/.minion-host is writable" "$T/doctor.1"'
check "doctor checks inside a tmux session" 'grep -q "gh is logged in inside tmux sessions" "$T/doctor.1" || grep -q "gh is logged in here but not inside tmux" "$T/doctor.1"'
check "doctor checks the project can be read from its host" 'grep -q "project remote1: file://.* is readable" "$T/doctor.1"'
"$M" project add remote2 "file://$T/origin.git" ws1 - clone=/nonexistent/checkout >/dev/null
D ws1 > "$T/doctor.2"; rc=$?
check "doctor fails a missing existing checkout" '[ $rc = 1 ] && grep -q "FAIL  project remote2: no git checkout at /nonexistent/checkout" "$T/doctor.2" && grep -q "host ws1 is NOT ready" "$T/doctor.2"'
D off nosuch > "$T/doctor.3"; rc=$?
check "doctor reports an unreachable host" '[ $rc = 1 ] && grep -q "FAIL  cannot reach the host (coder:down): workspace is stopped" "$T/doctor.3"'
check "doctor reports an unknown host" 'grep -q "FAIL  no host nosuch" "$T/doctor.3"'
check "minion-doctor.sh runs the same checks" 'PATH="$T/cbin:$PATH" "$ROOT/bin/minion-doctor.sh" local | grep -q "host local is ready"'

# Arguments to a Coder host arrive unchanged whether its login shell is bash or
# zsh (zsh expands a bare word starting with =, as in exact tmux targets =minion-x).
QWANT="<=minion-x><=minion-x:><two words><it's><>"
qargs() {  # <shell>: host_run on a Coder host whose login shell is <shell>
  mkdir -p "$T/qbin-$1"
  printf '#!/bin/sh\nshift 3\nexec %s -c "$*"\n' "$1" > "$T/qbin-$1/coder"; chmod +x "$T/qbin-$1/coder"
  PATH="$T/qbin-$1:$PATH" MINION_ROOT="$ROOT" bash -c '. "$MINION_ROOT/lib/common.sh"; . "$MINION_ROOT/lib/host.sh"
    host_run ws1 "=minion-x" "=minion-x:" "two words" "it'"'"'s" "" <<'"'EOF'"'
printf "<%s>" "$@"
EOF' 2>&1
}
QBASH=$(qargs bash)
check "host_run passes args literally through a bash login shell on a Coder host" '[ "$QBASH" = "$QWANT" ]'
if command -v zsh >/dev/null; then
  QZSH=$(qargs zsh)
  check "host_run passes the same args literally through a zsh login shell" '[ "$QZSH" = "$QWANT" ] && [ "$QZSH" = "$QBASH" ]'
else
  pass "host_run passes the same args literally through a zsh login shell (skipped: no zsh)"
fi

# A stand-in gh: `gh pr view <url>` serves $T/pr-<number>.json (else $T/pr.json),
# applying -q like gh does; `gh pr merge` records the url in $T/merged.
mkdir -p "$T/ghbin"
cat > "$T/ghbin/gh" <<EOF
#!/bin/bash
if [ "\$1 \$2" = "pr merge" ]; then echo "\$3" >> "$T/merged"; exit 0; fi
n=\$(printf '%s' "\$*" | grep -oE 'pull/[0-9]+' | head -n 1 | cut -d/ -f2)
f="$T/pr-\$n.json"; [ -f "\$f" ] || f="$T/pr.json"
q=''; while [ \$# -gt 0 ]; do [ "\$1" = -q ] && q=\$2; shift; done
if [ -n "\$q" ]; then jq -r "\$q" "\$f"; else cat "\$f"; fi
EOF
chmod +x "$T/ghbin/gh"

# review tasks: a project whose URL looks like GitHub but whose checkout's origin is
# the local bare repo, a PR ref in that origin, the stand-in gh, and review skills
# under a throwaway HOME.
git clone -q "$T/origin.git" "$T/rvscratch"
mkdir -p "$T/rvscratch/.claude/skills/rv-proj"; echo "base version" > "$T/rvscratch/.claude/skills/rv-proj/SKILL.md"
git -C "$T/rvscratch" add .claude; git -C "$T/rvscratch" commit -q -m "review skill"; git -C "$T/rvscratch" push -q origin HEAD:main
echo "pr version" > "$T/rvscratch/.claude/skills/rv-proj/SKILL.md"
git -C "$T/rvscratch" commit -q -am "the PR"; git -C "$T/rvscratch" push -q origin HEAD:refs/pull/7/head
PRHEAD=$(git -C "$T/rvscratch" rev-parse HEAD)
git clone -q "$T/origin.git" "$T/rvcheckout"
"$M" project add rvp https://github.com/acme/demo.git - - clone="$T/rvcheckout" >/dev/null
"$M" project add rvq git@github.com:acme/demo.git - - clone="$T/rvcheckout" review=nosuch >/dev/null
jq -n --arg h "$PRHEAD" '{state: "OPEN", baseRefName: "main", headRefOid: $h}' > "$T/pr-7.json"
# PR 8 was merged into main; its refs/pull/8/head stays, as on GitHub. PR 60 was closed unmerged.
git -C "$T/rvscratch" checkout -q -b pr8 origin/main; echo merged > "$T/rvscratch/merged.txt"
git -C "$T/rvscratch" add merged.txt; git -C "$T/rvscratch" commit -q -m "PR 8"
git -C "$T/rvscratch" push -q origin HEAD:refs/pull/8/head HEAD:main
PR8HEAD=$(git -C "$T/rvscratch" rev-parse HEAD)
jq -n --arg h "$PR8HEAD" '{state: "MERGED", baseRefName: "main", headRefOid: $h}' > "$T/pr-8.json"
jq -n '{state: "CLOSED", baseRefName: "main", headRefOid: "0000000000000000000000000000000000000000"}' > "$T/pr-60.json"
mkdir -p "$T/rvhome/.claude/skills/rv-test" "$T/rvhome/.agents/skills"
echo "user review skill" > "$T/rvhome/.claude/skills/rv-test/SKILL.md"; echo "checklist" > "$T/rvhome/.claude/skills/rv-test/checklist.md"
ln -s "$T/rvhome/.claude/skills/rv-test" "$T/rvhome/.agents/skills/rv-link"
RVU=https://github.com/acme/demo/pull
RV() { PATH="$T/ghbin:$PATH" HOME="$T/rvhome" "$M" spawn "$@" --mode headless --agent "$H" 2>&1; }
RVT() { echo "$MINION_HOME/host/tasks/$1"; }
RVM() { sed -n "s/^$2=//p" "$MINION_HOME/tasks/$1/meta"; }
out=$(RV rx --kind review --project rvp); rc=$?
check "a review needs --pr" '[ $rc != 0 ] && printf "%s" "$out" | grep -q "kind review needs --pr"'
check "--pr is only for reviews" 'RV rx --kind ship --project rvp --task x --pr $RVU/7 | grep -q "pr is only for --kind review"'
check "--base does not apply to a review" 'RV rx --kind review --project rvp --pr $RVU/7 --base main | grep -q "base does not apply to a review"'
check "--pr must be a PR URL" 'RV rx --kind review --project rvp --pr https://github.com/acme/demo/issues/7 | grep -q "must be a full GitHub PR URL"'
check "a PR from another repo is refused" 'RV rx --kind review --project rvp --pr https://github.com/other/demo/pull/7 | grep -q "is in other/demo, but project rvp is acme/demo"'
check "a PR closed without merging is refused" 'RV rx --kind review --project rvp --pr $RVU/60 | grep -q "is CLOSED; only open or merged PRs can be reviewed"'
check "--task is still required for ship and research" 'RV rx --kind ship --project rvp | grep -q "task or --task-file is required" && RV rx --kind research --project rvp | grep -q "task or --task-file is required"'
check "a missing --review-skill is refused" 'RV rx --kind review --project rvp --pr $RVU/7 --review-skill nosuch | grep -q "review skill nosuch not found on local (looked in" && [ ! -e "$MINION_HOME/host/worktrees/rx" ] && [ ! -e "$MINION_HOME/tasks/rx" ]'
check "a bad review skill name is refused" 'RV rx --kind review --project rvp --pr $RVU/7 --review-skill "a/../b" | grep -q "bad review skill name a/../b"'
RV rv1 --kind review --project rvp --pr $RVU/7 --review-skill rv-test >/dev/null
# (the fake worker's first turn adds a commit on top, so HEAD may already be one further)
check "a review worktree is at the PR head" 'W=$MINION_HOME/host/worktrees/rv1; [ "$(git -C "$W" rev-parse HEAD)" = "$PRHEAD" ] || [ "$(git -C "$W" rev-parse HEAD~1)" = "$PRHEAD" ]'
check "a review records the PR and head, never pr=" '[ "$(RVM rv1 review_pr)" = $RVU/7 ] && [ "$(RVM rv1 review_head)" = "$PRHEAD" ] && ! grep -q "^pr=" "$MINION_HOME/tasks/rv1/meta" && [ ! -s "$MINION_HOME/tasks/rv1/prs" ]'
check "a review brief has the review instructions and the PR" 'grep -q "^# Definition of done (review)" "$MINION_HOME/tasks/rv1/brief.md" && grep -q "$RVU/7" "$MINION_HOME/tasks/rv1/brief.md" && ! grep -q "{{" "$MINION_HOME/tasks/rv1/brief.md"'
check "status shows the reviewed PR" '"$M" status | grep "^rv1 " | grep -q "$RVU/7"'
check "a user review skill is copied whole into the task folder" '[ "$(RVM rv1 review_skill_from)" = user ] && grep -q "user review skill" "$(RVT rv1)/review-skill/SKILL.md" && [ -f "$(RVT rv1)/review-skill/checklist.md" ] && grep -q "$(RVT rv1)/review-skill/SKILL.md" "$MINION_HOME/tasks/rv1/brief.md"'
RV rv2 --kind review --project rvp --pr https://github.com/Acme/Demo/pull/7/ --review-skill rv-link >/dev/null
check "a symlinked skill is copied with its contents" '[ "$(RVM rv2 review_skill_from)" = user ] && [ ! -L "$(RVT rv2)/review-skill" ] && [ ! -L "$(RVT rv2)/review-skill/SKILL.md" ] && grep -q "user review skill" "$(RVT rv2)/review-skill/SKILL.md"'
"$M" done rv2 --discard >/dev/null
RV rv3 --kind review --project rvp --pr $RVU/7 --review-skill rv-proj >/dev/null
check "a project skill comes from the base branch, not the PR head" '[ "$(RVM rv3 review_skill_from)" = project ] && grep -q "base version" "$(RVT rv3)/review-skill/SKILL.md" && grep -q "pr version" "$MINION_HOME/host/worktrees/rv3/.claude/skills/rv-proj/SKILL.md"'
"$M" done rv3 --discard >/dev/null
RV rv4 --kind review --project rvq --pr $RVU/7 > "$T/rv4.out"
check "a project's missing skill warns and falls back to the built-in review" 'grep -q "review skill nosuch not found on local; using the built-in review" "$T/rv4.out" && [ "$(RVM rv4 review_skill_from)" = builtin ] && grep -q "Focus areas, in order" "$MINION_HOME/tasks/rv4/brief.md" && [ ! -e "$(RVT rv4)/review-skill" ]'
"$M" done rv4 --discard >/dev/null
check "init leaves REVIEW_SKILL empty: no review skill unless configured" 'grep -q "^REVIEW_SKILL= " "$MINION_HOME/config" && ! grep -q "review-pr" "$MINION_HOME/config" "$ROOT/lib/common.sh"'
RV rv0 --kind review --project rvp --pr $RVU/7 > "$T/rv0.out"
check "with no skill configured anywhere, a review uses the built-in review without a warning" '[ "$(RVM rv0 review_skill_from)" = builtin ] && grep -q "Focus areas, in order" "$MINION_HOME/tasks/rv0/brief.md" && ! grep -q "not found" "$T/rv0.out" && [ ! -e "$(RVT rv0)/review-skill" ]'
"$M" done rv0 --discard >/dev/null
echo "REVIEW_SKILL=rv-test" >> "$MINION_HOME/config"
RV rv7 --kind review --project rvp --pr $RVU/7 >/dev/null
check "REVIEW_SKILL in config picks the skill when neither the project nor spawn names one" '[ "$(RVM rv7 review_skill)" = rv-test ] && [ "$(RVM rv7 review_skill_from)" = user ] && grep -q "user review skill" "$(RVT rv7)/review-skill/SKILL.md"'
"$M" done rv7 --discard >/dev/null
RV rv5 --kind review --project rvp --pr $RVU/7 --review-skill none >/dev/null
check "--review-skill none uses the built-in review even when REVIEW_SKILL names one" '[ "$(RVM rv5 review_skill_from)" = builtin ] && grep -q "Focus areas, in order" "$MINION_HOME/tasks/rv5/brief.md"'
"$M" done rv5 --discard >/dev/null
RV rv6 --kind review --project rvp --pr $RVU/8 --review-skill none >/dev/null
check "a merged PR can be reviewed at its head, and its brief allows posting on it" 'W=$MINION_HOME/host/worktrees/rv6; { [ "$(git -C "$W" rev-parse HEAD)" = "$PR8HEAD" ] || [ "$(git -C "$W" rev-parse HEAD~1)" = "$PR8HEAD" ]; } && [ "$(RVM rv6 review_state)" = MERGED ] && [ "$(RVM rv6 review_head)" = "$PR8HEAD" ] && grep -q "which was MERGED when this task started" "$MINION_HOME/tasks/rv6/brief.md" && grep -q "Post only if it is .OPEN. or .MERGED." "$MINION_HOME/tasks/rv6/brief.md"'
"$M" done rv6 --discard >/dev/null
wait_for 15 'idle rv1 needs-decision'
"$M" send rv1 blue >/dev/null
wait_for 15 'idle rv1 done'
check "prune keeps a review that reported done without a report" 'P | grep -q "rv1 .*keep: reported done but wrote no report"'
"$M" send rv1 report >/dev/null
wait_for 15 'idle rv1 done && [ -s "$(RVT rv1)/report.md" ]'
check "prune finishes a review that wrote its report" 'P --yes | grep -q "rv1 .*cleaned up: worker reported done"'
check "cleanup deletes the review branch and keeps the report" '! git -C "$T/rvcheckout" rev-parse -q --verify refs/heads/minion/rv1 >/dev/null && "$M" report rv1 | grep -q "Answer: 42"'
check "a review's report downloads as markdown (CLI and web)" '[ "$("$M" report rv1 --save "$T/dl")" = "$T/dl/rv1-report.md" ] && grep -q "Answer: 42" "$T/dl/rv1-report.md" && curl -s -D "$T/rv.h" -o "$T/rv.body" -b "$T/jar" "http://127.0.0.1:$PORT/report/rv1?download=1" && head -n 1 "$T/rv.h" | grep -q " 200" && cmp -s "$T/rv.body" "$T/dl/rv1-report.md" && grep -i "^content-disposition:" "$T/rv.h" | grep -q "filename=\"rv1-report.md\""'

"$M" down >/dev/null

LIB() {  # run minion's own functions, with the stand-in gh and PR checks due now
  PATH="$T/ghbin:$PATH" MINION_HOME="$MINION_HOME" MINION_ROOT="$ROOT" bash -c '
    for f in common host agent inbox prs task watch prune slack; do . "$MINION_ROOT/lib/$f.sh"; done
    minion_load_config; BABYSIT_SECS=0; "$@"' _ "$@"
}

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

# PR babysitting: only changes the worker can act on reach it. Runs one poll at a
# time against the stand-in gh (the watcher is stopped).
mkdir -p "$T/bstask/inbox/handled" "$MINION_HOME/tasks/bs1"
git clone -q "$T/origin.git" "$T/bswt"; git -C "$T/bswt" checkout -q -b minion/bs1; git -C "$T/bswt" commit -q --allow-empty -m "bs work"
HEAD_A=$(git -C "$T/bswt" rev-parse HEAD)
printf 'id=bs1\nkind=ship\nproject=demo\nhost=local\nmode=headless\nbranch=minion/bs1\nbase=main\nworktree=%s\ntask_dir=%s\nstate=pr\npr=https://github.com/example/demo/pull/9\ncreated=1\n' "$T/bswt" "$T/bstask" > "$MINION_HOME/tasks/bs1/meta"
echo 'pr_sig=OPEN|false|MERGEABLE||true||0|0|abcdef12' >> "$MINION_HOME/tasks/bs1/meta"   # recorded by an older minion
PRJ() {  # <state> <mergeable> <draft> <head> <comments> <checks: pending|green|lint-failing>
  local checks
  case "$6" in
    pending) checks='[{"name":"test","status":"IN_PROGRESS","conclusion":""}]' ;;
    green) checks='[{"name":"test","status":"COMPLETED","conclusion":"SUCCESS"},{"name":"lint","status":"COMPLETED","conclusion":"SUCCESS"}]' ;;
    lint-failing) checks='[{"name":"test","status":"COMPLETED","conclusion":"SUCCESS"},{"name":"lint","status":"COMPLETED","conclusion":"FAILURE"}]' ;;
  esac
  jq -n --arg s "$1" --arg m "$2" --argjson d "$3" --arg h "$4" --argjson nc "$5" --argjson c "$checks" \
    '{state: $s, isDraft: $d, mergeable: $m, reviewDecision: "", headRefOid: $h, headRefName: "minion/bs1", baseRefName: "main", statusCheckRollup: $c, comments: [range($nc) | {}], reviews: []}' > "$T/pr.json"
  LIB babysit_task bs1
}
NMSG() { ls "$T/bstask/inbox/"*.msg 2>/dev/null | wc -l | tr -d ' '; }
ALL() { cat "$T/bstask/inbox/"*.msg; }   # message names sort by second, so check all (counts show which are new)
PRJ OPEN MERGEABLE false "$HEAD_A" 0 pending
check "the first poll (even after an older minion's record) only records the PR" '[ "$(NMSG)" = 0 ]'
PRJ OPEN UNKNOWN false "$HEAD_A" 0 pending; PRJ OPEN MERGEABLE false "$HEAD_A" 0 pending; PRJ OPEN UNKNOWN false "$HEAD_A" 0 pending
check "mergeability flipping to UNKNOWN and back is not news" '[ "$(NMSG)" = 0 ]'
PRJ OPEN MERGEABLE false "$HEAD_A" 0 green
check "all checks passing is news" '[ "$(NMSG)" = 1 ] && ALL | grep -q "changed: all checks passed"'
PRJ OPEN UNKNOWN false "$HEAD_A" 0 green; PRJ OPEN MERGEABLE false "$HEAD_A" 0 green
check "... once per commit" '[ "$(NMSG)" = 1 ]'
PRJ OPEN MERGEABLE false "$HEAD_A" 0 lint-failing
check "a newly failing check is news" '[ "$(NMSG)" = 2 ] && ALL | grep -q "changed: failing checks: lint"'
git -C "$T/bswt" commit -q --allow-empty -m "fix lint"; HEAD_B=$(git -C "$T/bswt" rev-parse HEAD)
PRJ OPEN MERGEABLE false "$HEAD_B" 0 pending
check "the worker's own push is not news" '[ "$(NMSG)" = 2 ]'
PRJ OPEN MERGEABLE false 0123456789abcdef0123456789abcdef01234567 0 pending
check "commits from someone else are news" '[ "$(NMSG)" = 3 ] && ALL | grep -q "new commits pushed by someone else"'
PRJ OPEN MERGEABLE false 0123456789abcdef0123456789abcdef01234567 2 pending
check "new comments are news" '[ "$(NMSG)" = 4 ] && ALL | grep -q "2 new comment(s)"'
PRJ OPEN CONFLICTING false 0123456789abcdef0123456789abcdef01234567 2 pending
check "a real merge conflict is news" '[ "$(NMSG)" = 5 ] && ALL | grep -q "now has merge conflicts"'
PRJ OPEN UNKNOWN false 0123456789abcdef0123456789abcdef01234567 2 pending
check "UNKNOWN keeps the last known conflict" '[ "$(NMSG)" = 5 ]'
PRJ MERGED MERGEABLE false 0123456789abcdef0123456789abcdef01234567 2 green
check "a merge tells the worker to finish" '[ "$(NMSG)" = 6 ] && ALL | grep -q "was merged, and every PR of this task is now merged or closed. Report done"'

# One task, several PRs: a 3-PR stack, reported, followed, merged in order, cleaned up.
U=https://github.com/example/demo/pull
mkdir -p "$T/mstask/inbox/handled" "$MINION_HOME/tasks/ms1"
printf 'id=ms1\nkind=ship\nproject=demo\nhost=local\nmode=headless\nbranch=minion/ms1\nbase=main\nworktree=%s\ntask_dir=%s\nstate=working\ncreated=1\n' "$T/mswt" "$T/mstask" > "$MINION_HOME/tasks/ms1/meta"
git clone -q "$T/origin.git" "$T/mswt"
git -C "$T/mswt" checkout -q -b minion/ms1; git -C "$T/mswt" commit -q --allow-empty -m "part 1"
git -C "$T/mswt" checkout -q -b minion/ms1.2; git -C "$T/mswt" commit -q --allow-empty -m "part 2"
git -C "$T/mswt" push -q origin minion/ms1 minion/ms1.2 2>/dev/null
PRF() {  # <number> <state> <head branch> <base branch>
  jq -n --arg s "$2" --arg hb "$3" --arg bb "$4" --arg h "$(git -C "$T/mswt" rev-parse -q --verify "$3" 2>/dev/null || echo 0000000000000000000000000000000000000000)" \
    '{state: $s, isDraft: false, mergeable: "MERGEABLE", reviewDecision: "", headRefOid: $h, headRefName: $hb, baseRefName: $bb, statusCheckRollup: [{name: "test", status: "IN_PROGRESS", conclusion: ""}], comments: [], reviews: []}' > "$T/pr-$1.json"
}
MSN() { ls "$T/mstask/inbox/"*.msg 2>/dev/null | wc -l | tr -d ' '; }
MSALL() { cat "$T/mstask/inbox/"*.msg; }
LIB handle_status_line ms1 "1 pr: $U/31 (part 1 of 3)"
LIB handle_status_line ms1 "2 blocked: waiting for $U/99 to merge first"
LIB handle_status_line ms1 "3 pr: $U/32 (part 2 of 3)"
check "each pr: report adds a PR to the task, with the plan's size" '[ "$(LIB pr_count ms1)" = 2 ] && grep -q "^prs_planned=3$" "$MINION_HOME/tasks/ms1/meta"'
check "a PR mentioned in another report is not taken as the task's" '! grep -q "pull/99" "$MINION_HOME/tasks/ms1/prs"'
PRF 31 OPEN minion/ms1 main; PRF 32 OPEN minion/ms1.2 minion/ms1
LIB babysit_task ms1
check "the watcher follows every PR and learns its branches" 'grep -q "^pr1_branch=minion/ms1$" "$MINION_HOME/tasks/ms1/meta" && grep -q "^pr2_base=minion/ms1$" "$MINION_HOME/tasks/ms1/meta" && [ "$(MSN)" = 0 ]'
check "status sums up the PRs" '"$M" status | grep "^ms1 " | grep -q "2 PRs: 0 merged, 2 open"'
check "merge needs --pr when a task has several open PRs" '"$M" merge ms1 --approved "yes" 2>&1 | grep -q "2 open PRs"'
check "a stacked PR cannot be merged before the one under it" 'PATH="$T/ghbin:$PATH" "$M" merge ms1 --pr 2 --approved "yes" 2>&1 | grep -q "stacked on PR 1"'
PATH="$T/ghbin:$PATH" "$M" merge ms1 --pr 1 --approved "merge part 1" >/dev/null
check "merging one PR records that PR's approval" 'grep -q "^$U/31$" "$T/merged" && grep -q "^pr1_merge_approved=merge part 1$" "$MINION_HOME/tasks/ms1/meta"'
PRF 31 MERGED minion/ms1 main
LIB babysit_task ms1
check "a merge in the stack tells the worker which PR to rebase" '[ "$(MSN)" = 1 ] && MSALL | grep -q "PR 2 ($U/32) is stacked on it: rebase its branch minion/ms1.2 onto origin/main"'
check "the task carries on while PRs remain" '[ "$(sed -n "s/^state=//p" "$MINION_HOME/tasks/ms1/meta")" != merged ]'
PRF 32 OPEN minion/ms1.2 main
LIB babysit_task ms1
PATH="$T/ghbin:$PATH" "$M" merge ms1 --pr 2 --approved "merge part 2" >/dev/null
check "once rebased onto the base branch, the next PR can be merged" 'grep -q "^$U/32$" "$T/merged"'
PRF 32 MERGED minion/ms1.2 main
LIB babysit_task ms1
check "with PRs of the plan still unopened, the worker is told to open the next" 'MSALL | grep -q "your plan has 3 PRs, so open the next one"'
check "prune does not finish a task whose plan is incomplete" 'PATH="$T/ghbin:$PATH" "$M" prune | grep -q "ms1 .*keep: 2 of its 3 planned PRs are done"'
git -C "$T/mswt" checkout -q -b minion/ms1.3 origin/main; git -C "$T/mswt" commit -q --allow-empty -m "part 3"; git -C "$T/mswt" push -q origin minion/ms1.3 2>/dev/null
LIB handle_status_line ms1 "4 pr: $U/34 (part 3 of 3)"
PRF 34 OPEN minion/ms1.3 main; LIB babysit_task ms1
PRF 34 MERGED minion/ms1.3 main; LIB babysit_task ms1
check "when every PR of the plan is finished, the task is" 'MSALL | grep -q "every PR of this task is now merged or closed. Report done" && [ "$(sed -n "s/^state=//p" "$MINION_HOME/tasks/ms1/meta")" = merged ]'
git -C "$T/mswt" checkout -q minion/ms1.2; git -C "$T/mswt" commit -q --allow-empty -m "unpushed"
check "cleanup checks every branch of the task for unpushed work" 'PATH="$T/ghbin:$PATH" "$M" prune | grep -q "ms1 .*cleanup refuses: 1 commit(s) on minion/ms1.2 not pushed"'
git -C "$T/mswt" push -q origin minion/ms1.2 2>/dev/null
check "a finished multi-PR task can be cleaned up" 'PATH="$T/ghbin:$PATH" "$M" prune | grep -q "ms1 .*would clean up: all 3 PRs merged or closed"'

# The Slack mirror: one post per forwarded status line, naming the task and linking its PR
check "a Slack post names the task and links its PR" '[ "$(LIB slack_status_text ms1 paused "waiting for the checks")" = "*ms1* · paused: waiting for the checks <$U/34>" ]'
check "... without repeating a PR link the line already has" '[ "$(LIB slack_status_text ms1 ready "$U/34")" = "*ms1* · ready: $U/34" ]'
check "... a review links the PR it reviews" '[ "$(LIB slack_status_text rv1 done "risk LOW; nothing posted")" = "*rv1* · done: risk LOW; nothing posted <$(sed -n "s/^review_pr=//p" "$MINION_HOME/tasks/rv1/meta")>" ]'
check "... and a task without a PR gets no link" '[ "$(LIB slack_status_text t1 done "the answer is 42")" = "*t1* · done: the answer is 42" ]'
printf 'slack_channel=C1\nslack_ts=111.2\n' >> "$MINION_HOME/tasks/ms1/meta"
MIRROR="$T/mirror.slack" LIB eval 'SLACK_ENABLED=1; slack_post() { printf "%s|%s|%s\n" "$1" "$2" "$3" >> "$MIRROR"; }; handle_status_line ms1 "5 working: busy"; handle_status_line ms1 "6 blocked: GitHub is not signed in here"'
check "the watcher mirrors each non-working status line as one Slack post in the task's thread" '[ "$(wc -l < "$T/mirror.slack" | tr -d " ")" = 1 ] && [ "$(cat "$T/mirror.slack")" = "C1|111.2|*ms1* · blocked: GitHub is not signed in here <$U/34>" ]'
# A review bound to a shared channel's thread is quiet there: its lines go to the supervisor only,
# tagged; in the user's DM it is mirrored as before, like ship and research tasks everywhere.
mkdir -p "$MINION_HOME/tasks/rq1" "$MINION_HOME/tasks/rq2"
printf 'id=rq1\nkind=review\nproject=demo\nhost=local\nreview_pr=https://github.com/example/demo/pull/5\nstate=working\nslack_channel=CREV\nslack_ts=8.1\ncreated=1\n' > "$MINION_HOME/tasks/rq1/meta"
sed 's/rq1/rq2/; s/^slack_channel=.*/slack_channel=D3/' "$MINION_HOME/tasks/rq1/meta" > "$MINION_HOME/tasks/rq2/meta"
RQ="needs-decision: review of https://github.com/example/demo/pull/5: risk MEDIUM; posted 0 comment(s). Your call: #1 LOW api/x.py:40 retries forever. Already raised by others: #2 HIGH db/m.py:12 drops the index (already raised by alice). Reply in this thread \"post: 1\" or \"post: none\"."
MIRROR="$T/quiet.slack" RQ="$RQ" LIB eval 'SLACK_ENABLED=1; slack_post() { printf "%s|%s|%s\n" "$1" "$2" "$3" >> "$MIRROR"; }; handle_status_line rq1 "7 $RQ"; handle_status_line rq1 "8 done: nothing more posted"; handle_status_line rq2 "9 $RQ"'
check "a review in a shared channel's thread posts none of its status lines there" '! grep -q "^CREV|" "$T/quiet.slack"'
check "... they reach the supervisor, tagged as not posted" 'grep -rqF "[rq1] $RQ [quiet: not posted to the shared Slack thread CREV:8.1]" "$MINION_HOME/supervisor/inbox" && grep -rqF "[rq1] done: nothing more posted [quiet: not posted" "$MINION_HOME/supervisor/inbox"'
check "... while a review in the user's DM is mirrored there as written" '[ "$(cat "$T/quiet.slack")" = "D3|8.1|*rq2* · $RQ" ]'
check "the review brief's decision line stands on its own: findings, ones already raised, how to answer, no commands" 'B=$ROOT/templates/dod-review.md; grep -q "Your call: #<n> <SEV> <file:line>: <what goes wrong>" "$B" && grep -q "Already raised by others: #<n> <SEV> <file:line>: <what goes wrong> (already raised by <login>)" "$B" && grep -q "Reply in this thread \"post: 1,3\"" "$B" && ! grep -q "(minion report" "$B"'
check "the supervisor contract keeps reviews in shared threads quiet and posts a result only once the user approves" 'A=$MINION_HOME/supervisor/AGENTS.md; grep -q "^## Reviews in shared Slack threads are quiet" "$A" && grep -q "only after they approve it" "$A" && grep -q "already raised by <login>" "$A"'

# Review DMs: a review's decisions and results also reach the owner's DM, one thread per review
# (the root first, later lines as replies, the root edited to say where things stand).
echo DOWN > "$MINION_HOME/state/slack.dm"
RDMETA() {  # <id> [<extra meta lines>]: a review of PR 5, waiting, local, with a task folder
  mkdir -p "$MINION_HOME/tasks/$1" "$T/rdtask/$1/inbox"
  printf 'id=%s\nkind=review\nproject=demo\nhost=local\nmode=interactive\nreview_pr=https://github.com/example/demo/pull/5\nstate=working\ntask_dir=%s\ncreated=1\n%s' "$1" "$T/rdtask/$1" "${2:-}" > "$MINION_HOME/tasks/$1/meta"
}
RDM() { sed -n "s/^$2=//p" "$MINION_HOME/tasks/$1/meta" | tail -n 1; }
# A stand-in Slack: posts print a ts (50.<line>) like chat.postMessage; edits are flattened to one line.
DMLIB() { DM="$T/dm.slack" LIB eval "SLACK_ENABLED=1; slack_post() { n=\$(( \$(cat \"\$DM\" 2>/dev/null | wc -l) + 1 )); printf 'post|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" >> \"\$DM\"; echo 50.\$n; }; slack_update() { printf 'update|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$(printf '%s' \"\$3\" | tr '\n' '~')\" >> \"\$DM\"; }; $1"; }
RDQ="needs-decision: review of https://github.com/example/demo/pull/5: risk MEDIUM; posted 0 comment(s). Your call: #1 LOW api/x.py:40 retries forever. Reply in this thread \"post: 1\" or \"post: none\"."
RDMETA rd1 'slack_channel=CREV
slack_ts=8.1
'
DMLIB "handle_status_line rd1 '1 $RDQ'"
check "a quiet review's needs-decision starts one DM thread for it, and nothing in the shared thread" '[ "$(cat "$T/dm.slack")" = "post|DOWN|-|*Review needs your call* · ${RDQ#needs-decision: }" ] && [ "$(RDM rd1 slack_dm_ts)" = 50.1 ]'
check "... the supervisor's line says it went to the DM as well" 'grep -rqF "[rd1] $RDQ [quiet: not posted to the shared Slack thread CREV:8.1; sent to the user'"'"'s Slack DM]" "$MINION_HOME/supervisor/inbox"'
check "... and each question a review asks is numbered" '[ "$(RDM rd1 dm_seq)" = 1 ]'
DMLIB "handle_status_line rd1 '2 done: posted 1 more comment(s) (https://github.com/example/demo/pull/5#pullrequestreview-9)'"
check "its later lines are replies in that thread, and the root says where things stand" '[ "$(sed -n 3p "$T/dm.slack")" = "post|DOWN|50.1|*Review done* · posted 1 more comment(s) (https://github.com/example/demo/pull/5#pullrequestreview-9)" ] && sed -n 2p "$T/dm.slack" | grep -qF "update|DOWN|50.1|*Review needs your call* · review of https://github.com/example/demo/pull/5: risk MEDIUM;" && sed -n 2p "$T/dm.slack" | grep -qF "~Now: done: posted 1 more comment(s)"'
RDMETA rd2
: > "$T/dm.slack"; DMLIB "handle_status_line rd2 '3 done: risk LOW; no concerns found'"
check "a review started from the terminal (no thread) DMs its result too, with the PR link" '[ "$(cat "$T/dm.slack")" = "post|DOWN|-|*Review done* · risk LOW; no concerns found <https://github.com/example/demo/pull/5>" ] && grep -rqF "[rd2] done: risk LOW; no concerns found [sent to the user'"'"'s Slack DM]" "$MINION_HOME/supervisor/inbox"'
RDMETA rd3 'slack_channel=D3
slack_ts=8.1
'
: > "$T/dm.slack"; DMLIB "handle_status_line rd3 '4 done: risk LOW; no concerns found'"
check "a review whose thread is already the DM gets no second thread" '[ "$(cat "$T/dm.slack")" = "post|D3|8.1|*rd3* · done: risk LOW; no concerns found <https://github.com/example/demo/pull/5>" ] && [ -z "$(RDM rd3 slack_dm_ts)" ]'
RDMETA rd4; sed 's/^kind=review$/kind=ship/; s/rd4/rd5/' "$MINION_HOME/tasks/rd4/meta" > "$T/rd5.meta"; mkdir -p "$MINION_HOME/tasks/rd5"; mv "$T/rd5.meta" "$MINION_HOME/tasks/rd5/meta"
: > "$T/dm.slack"; DMLIB "SLACK_DM_KINDS=; handle_status_line rd4 '5 done: risk LOW; no concerns found'; SLACK_DM_KINDS=review; handle_status_line rd5 '6 done: shipped'"
check "SLACK_DM_KINDS= turns it off, and ship tasks send nothing to the DM" '[ ! -s "$T/dm.slack" ] && [ -z "$(RDM rd4 slack_dm_ts)" ] && [ -z "$(RDM rd5 slack_dm_ts)" ]'
check "it is on by default, for reviews only" 'grep -q "^SLACK_DM_KINDS=review " "$MINION_HOME/config"'
# A review someone else asked for: the owner hears at once, in the thread its results follow in
RDMETA rd6
: > "$T/dm.slack"; DMLIB ". \"\$MINION_ROOT/lib/slack.sh\"; SLACK_BOT_TOKEN=x; SLACK_OWNER_ID=UOWN; slack_post() { n=\$(( \$(cat \"\$DM\" | wc -l) + 1 )); printf 'post|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" >> \"\$DM\"; echo 50.\$n; }; cmd_slack thread rd6 CREV:9.1 --requester '<@U2>' >/dev/null"
check "a review requested by someone else DMs the owner at start: who asked, the PR, a link to the thread" '[ "$(sed -n 2p "$T/dm.slack")" = "post|DOWN|-|<@U2> asked for a review of <https://github.com/example/demo/pull/5> in <#CREV> (<https://slack.com/archives/CREV/p91|their thread>). I'"'"'m on it; what it finds, and any call for you, will follow in this thread." ] && [ "$(RDM rd6 slack_dm_ts)" = 50.2 ] && [ "$(RDM rd6 requested_by)" = U2 ]'
RDMETA rd7
: > "$T/dm.slack"; DMLIB ". \"\$MINION_ROOT/lib/slack.sh\"; SLACK_BOT_TOKEN=x; SLACK_OWNER_ID=UOWN; slack_post() { printf 'post|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" >> \"\$DM\"; echo 50.1; }; cmd_slack thread rd7 CREV:9.2 --requester UOWN >/dev/null"
check "... but not one the owner asked for" '[ "$(wc -l < "$T/dm.slack" | tr -d " ")" = 1 ] && [ -z "$(RDM rd7 slack_dm_ts)" ]'
# Slack refusing the DM: kept, retried by the watcher, then the supervisor is told
RDMETA rd8
DMLIB "slack_post() { return 1; }; handle_status_line rd8 '7 done: risk LOW; no concerns found'"
check "a DM Slack refused is kept for the watcher to retry, and the supervisor's line does not claim it was sent" '[ "$(RDM rd8 dm_pending)" = "done|risk LOW; no concerns found" ] && grep -rqF "[rd8] done: risk LOW; no concerns found" "$MINION_HOME/supervisor/inbox" && ! grep -rqF "[rd8] done: risk LOW; no concerns found [sent" "$MINION_HOME/supervisor/inbox"'
DMLIB "slack_post() { return 1; }; slack_dm_retry rd8; slack_dm_retry rd8"
check "... it is retried each round" '[ "$(RDM rd8 dm_tries)" = 2 ] && [ -n "$(RDM rd8 dm_pending)" ] && ! grep -rq "^\[rd8\] watcher: could not send" "$MINION_HOME/supervisor/inbox"'
DMLIB "slack_post() { return 1; }; slack_dm_retry rd8"
check "... and after three retries the supervisor is told to handle it" '[ -z "$(RDM rd8 dm_pending)" ] && grep -rq "^\[rd8\] watcher: could not send the user.s Slack DM about this review.s done line" "$MINION_HOME/supervisor/inbox"'
RDMETA rd9
DMLIB "slack_post() { return 1; }; handle_status_line rd9 '8 done: risk LOW; no concerns found'"
: > "$T/dm.slack"; DMLIB "slack_dm_retry rd9"
check "... a retry that gets through posts it and clears it" '[ "$(cat "$T/dm.slack")" = "post|DOWN|-|*Review done* · risk LOW; no concerns found <https://github.com/example/demo/pull/5>" ] && [ -z "$(RDM rd9 dm_pending)" ]'
# minion decide: the first answer to each question wins, from anywhere
RDMETA rda
LIB handle_status_line rda "9 $RDQ"
RDIN() { cat "$T/rdtask/rda/inbox/"*.msg 2>/dev/null; }
"$M" decide rda "post: 1" --from slack-dm --words "post 1 please" > "$T/rd.out" 2>&1; rc=$?
check "minion decide sends the first answer to the worker, with where and how the user said it" '[ $rc = 0 ] && [ "$(RDIN)" = "post: 1 (user via slack-dm: '"'"'post 1 please'"'"')" ] && grep -q "^decided: sent" "$T/rd.out"'
check "... records it, and tells the supervisor so it stops asking" 'RDM rda decided_1 | grep -q "^slack-dm|[0-9]*|[0-9][0-9]:[0-9][0-9]|post: 1$" && grep -rqF "[rda] decided from slack-dm: post: 1" "$MINION_HOME/supervisor/inbox"'
"$M" decide rda "post: none" --from supervisor --words "none" > "$T/rd.out" 2>&1; rc=$?
check "a second answer is refused with exit 3 and what was answered first, and sends nothing" '[ $rc = 3 ] && grep -q "already answered from slack-dm at [0-9:]*: post: 1" "$T/rd.out" && [ "$(ls "$T/rdtask/rda/inbox/" | grep -c msg)" = 1 ]'
"$M" send rda "post: 2" > "$T/rd.out" 2>&1; rc=$?
check "minion send of a review's post: answer goes through the same guard" '[ $rc = 3 ] && grep -q "already answered" "$T/rd.out" && [ "$(ls "$T/rdtask/rda/inbox/" | grep -c msg)" = 1 ]'
"$M" send rda "why #3?" >/dev/null 2>&1
check "... other steering still goes straight to the worker" '[ "$(ls "$T/rdtask/rda/inbox/" | grep -c msg)" = 2 ]'
LIB handle_status_line rda "10 $RDQ"
check "a re-review's new question is numbered after the first" '[ "$(RDM rda dm_seq)" = 2 ]'
"$M" decide rda "post: 1" --from slack-dm --seq 1 > "$T/rd.out" 2>&1; rc=$?
check "an answer to the older question is refused as out of date" '[ $rc != 0 ] && [ $rc != 3 ] && grep -q "out of date" "$T/rd.out" && [ "$(ls "$T/rdtask/rda/inbox/" | grep -c msg)" = 2 ]'
MINION_FROM=web "$M" send rda "post: none" > "$T/rd.out" 2>&1; rc=$?
check "... while the new question takes a new answer, from the web page too" '[ $rc = 0 ] && grep -rqx "post: none (user via web)" "$T/rdtask/rda/inbox/" && [ "$(ls "$T/rdtask/rda/inbox/" | grep -c msg)" = 3 ]'
check "minion decide refuses other kinds, tasks not asking, and answers that are not post:" '! "$M" decide rd5 "post: 1" --from cli 2>/dev/null && ! "$M" decide rd2 "post: 1" --from cli 2>/dev/null && ! "$M" decide rda "yes" --from cli 2>/dev/null && ! "$M" decide rda "post: 1" 2>/dev/null'
check "the supervisor contract relays reviews in chat even when the DM went out, and answers with minion decide" 'A=$MINION_HOME/supervisor/AGENTS.md; grep -q "^## Review DMs" "$A" && grep -q "even when the DM went out" "$A" && grep -q "minion decide <id> \"post: 2,5\" --from supervisor" "$A" && grep -q "decided from <where>" "$A" && ! grep -q "minion send <id> \"post:" "$A" && grep -q -- "--requester <@user>" "$A"'
# Review cards: built from the worker's findings.json, with checkboxes and Post buttons
FINDINGS() {  # <id> <number of findings to decide>: a findings.json like a worker writes
  jq -n --argjson k "$2" '{pr: "https://github.com/example/demo/pull/5", title: "Retry <jobs> & more", author: "dev1", head: "abc1234",
    risk: "MEDIUM", risk_reason: "Touches the job runner.", posted: [{url: "https://github.com/example/demo/pull/5#pullrequestreview-1", findings: [1]}],
    findings: ([{n: 1, sev: "HIGH", conf: "high", where: "a.py:1", what: "x", comment: "c", action: "posted"},
                {n: 2, sev: "HIGH", conf: "high", where: "db/m.py:12", what: "drops the index", comment: "", action: "already_raised", raised_by: "dev2"},
                {n: 4, sev: "NIT", conf: "low", where: "b.py:2", what: "naming", comment: "", action: "already_raised", raised_by: "dev3"}]
               + [range($k) | {n: (. * 3 + 3), sev: "LOW", conf: "high", where: "api/u.py:\(. + 40)", what: "retries <forever>", comment: "Cap it.", action: "decide"}])}' > "$T/rdtask/$1/findings.json"
}
# A stand-in Slack that records blocks: posts print a ts; "post|ch|thread|text|blocks", "update|ch|ts|blocks".
CARDLIB() { DM="$T/card.slack" LIB eval "SLACK_ENABLED=1; slack_post() { n=\$(( \$(cat \"\$DM\" 2>/dev/null | wc -l) + 1 )); printf 'post|%s|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" \"\${4:-}\" >> \"\$DM\"; echo 60.\$n; }; slack_update() { printf 'update|%s|%s|%s\n' \"\$1\" \"\$2\" \"\${4:-}\" >> \"\$DM\"; }; $1"; }
CARD() { sed -n "${1}p" "$T/card.slack" | cut -d'|' -f5-; }   # the blocks of line <n>
RDMETA rdc; FINDINGS rdc 2
: > "$T/card.slack"; CARDLIB "handle_status_line rdc '11 $RDQ'"
check "a review's decision reaches the DM as a card: title, PR link, who asked or where, risk, what was posted" 'CARD 1 | jq -e ".[0].text.text == \"Review: Retry <jobs> & more\" and (.[1].elements[0].text | startswith(\"<https://github.com/example/demo/pull/5|example/demo#5> · by dev1 · started from the terminal or the web page\")) and (.[2].text.text | contains(\"*Risk: MEDIUM* — Touches the job runner.\") and contains(\"Posted 1 comment(s): <https://github.com/example/demo/pull/5#pullrequestreview-1|review>\"))" >/dev/null'
check "... one section per finding to decide, with severity, confidence, place, what goes wrong (escaped) and the draft" 'CARD 1 | jq -e "[.[] | select(.type == \"section\" and (.text.text | startswith(\"*#\")))] | length == 2 and (.[0].text.text == \"*#3 LOW* · high confidence · \`api/u.py:40\`\nretries &lt;forever&gt;\n> Draft: Cap it.\")" >/dev/null'
check "... checkboxes for them, and Post selected / Post all / Post none for this question" 'CARD 1 | jq -e "([.[] | select(.block_id == \"pick\") | .elements[0].options[].value] == [\"3\", \"6\"]) and ([.[] | select(.block_id == \"answer\") | .elements[] | [.action_id, .value]] == [[\"minion_post_selected\", \"rdc:1\"], [\"minion_post_all\", \"rdc:1:3,6\"], [\"minion_post_none\", \"rdc:1\"]])" >/dev/null'
check "... and the findings others already raised: serious ones named, minor ones counted" 'CARD 1 | jq -e "any(.[]; .type == \"context\" and .elements[0].text == \"Already raised by others: #2 HIGH \`db/m.py:12\`: drops the index (raised by dev2) · +1 minor\")" >/dev/null && [ "$(RDM rdc dm_card_ts)" = 60.1 ] && [ -s "$MINION_HOME/tasks/rdc/dm_card.json" ]'
: > "$T/card.slack"; CARDLIB 'slack_dm_now rdc "decided (slack-dm, 10:00): post: 3; posting…"'
check "a decision edits the card: buttons and checkboxes gone, the answer shown" '[ "$(cut -d"|" -f1-3 "$T/card.slack")" = "update|DOWN|60.1" ] && cut -d"|" -f4- "$T/card.slack" | jq -e "(map(.type) | index(\"actions\")) == null and .[-1].elements[0].text == \"Now: decided (slack-dm, 10:00): post: 3; posting…\" and any(.[]; .block_id == \"footer\")" >/dev/null'
RDMETA rdd; FINDINGS rdd 12
: > "$T/card.slack"; CARDLIB "handle_status_line rdd '12 $RDQ'"
check "more than 10 findings to decide: 10 checkboxes, the rest by reply, Post all takes every one" 'CARD 1 | jq -e "([.[] | select(.block_id == \"pick\") | .elements[0].options | length] == [10]) and any(.[]; .type == \"context\" and .elements[0].text == \"+2 more: reply with their numbers\") and ([.[] | select(.block_id == \"answer\") | .elements[1].value] == [\"rdd:1:3,6,9,12,15,18,21,24,27,30,33,36\"]) and length <= 50" >/dev/null'
RDMETA rde; echo '{"risk": "LOW", "findings": [{"n": "1", "sev": "LOW", "action": "decide"}]}' > "$T/rdtask/rde/findings.json"
: > "$T/card.slack"; CARDLIB "handle_status_line rde '13 $RDQ'"
check "an invalid findings.json falls back to the plain line" '[ "$(cat "$T/card.slack")" = "post|DOWN|-|*Review needs your call* · ${RDQ#needs-decision: }|" ] && grep -q "findings.json of rde is not valid" "$MINION_HOME/state/minion.log"'
RDMETA rdf; FINDINGS rdf 1
: > "$T/card.slack"; CARDLIB 'slack_post() { [ -n "${4:-}" ] && return 1; printf "post|%s|%s|%s|\n" "$1" "$2" "$3" >> "$DM"; echo 61.1; }; handle_status_line rdf "14 done: risk LOW; posted 1 comment(s)"'
check "a card Slack refuses is posted again as plain text" '[ "$(cat "$T/card.slack")" = "post|DOWN|-|*Review done* · risk LOW; posted 1 comment(s) <https://github.com/example/demo/pull/5>|" ] && [ "$(RDM rdf slack_dm_ts)" = 61.1 ] && [ -z "$(RDM rdf dm_card_ts)" ]'
RDMETA rdg 'slack_channel=D3
slack_ts=8.1
'; FINDINGS rdg 1
: > "$T/card.slack"; CARDLIB "handle_status_line rdg '15 $RDQ'"
check "a review whose thread is the DM gets its card there, in place of the plain line" '[ "$(cut -d"|" -f1-3 "$T/card.slack")" = "post|D3|8.1" ] && CARD 1 | jq -e "any(.[]; .block_id == \"answer\")" >/dev/null && [ -z "$(RDM rdg slack_dm_ts)" ] && [ "$(RDM rdg dm_card_ts)" = 60.1 ]'
check "the review brief has the worker write findings.json before each decision or result" 'B=$ROOT/templates/dod-review.md; grep -q "^# Write findings.json" "$B" && grep -q "Before every .needs-decision:. or .done:. report" "$B" && grep -q "\"action\": \"decide\"" "$B"'
# A quiet review's result line: proposed in the DM with buttons, posted to the shared thread once
LINELIB() { DM="$T/line.slack" LIB eval "SLACK_ENABLED=1; SLACK_BOT_TOKEN=x; slack_post() { n=\$(( \$(cat \"\$DM\" 2>/dev/null | wc -l) + 1 )); printf 'post|%s|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" \"\${4:-}\" >> \"\$DM\"; echo 70.\$n; }; slack_update() { printf 'update|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" >> \"\$DM\"; }; $1"; }
RDMETA rdl 'slack_channel=CREV
slack_ts=8.1
slack_dm_ts=50.9
'
LINE="Risk LOW; posted 1 comment (https://github.com/example/demo/pull/5#pullrequestreview-1). #2 HIGH db/m.py:12 drops the index, already raised by dev2."
: > "$T/line.slack"; LINELIB "cmd_slack propose-line rdl '$LINE' > \"\$DM.out\""
check "propose-line stores the line and shows it in the review's DM thread with Post to thread / Don't post" '[ "$(RDM rdl thread_line)" = "$LINE" ] && [ "$(cut -d"|" -f1-3 "$T/line.slack")" = "post|DOWN|50.9" ] && cut -d"|" -f5- "$T/line.slack" | jq -e "([.[1].elements[] | [.action_id, .value]] == [[\"minion_line_post\", \"rdl\"], [\"minion_line_skip\", \"rdl\"]]) and (.[0].text.text | contains(\"<https://slack.com/archives/CREV/p81|the thread in <#CREV>>\") and contains(\">$LINE\"))" >/dev/null && [ "$(RDM rdl thread_line_ts)" = 70.1 ] && grep -q "Post to thread / Don.t post" "$T/line.slack.out"'
check "... and nothing goes to the shared thread yet" '! grep -q "^post|CREV|" "$T/line.slack"'
: > "$T/line.slack"; LINELIB "( MINION_FROM=slack-dm cmd_slack post-line rdl >/dev/null )"
check "Post to thread posts it once in the shared thread, tells the supervisor and settles the proposal" '[ "$(sed -n 1p "$T/line.slack")" = "post|CREV|8.1|$LINE|" ] && [ "$(sed -n 2p "$T/line.slack")" = "update|DOWN|70.1|Posted to the shared thread: $LINE" ] && RDM rdl thread_line_done | grep -q "^posted|slack-dm|" && grep -rqF "[rdl] result line posted to the shared Slack thread (from slack-dm): $LINE" "$MINION_HOME/supervisor/inbox"'
: > "$T/line.slack"; LINELIB "( cmd_slack post-line rdl --text 'again' ) 2>\"\$DM.err\"; echo \$? > \"\$DM.rc\"; ( cmd_slack skip-line rdl ) 2>>\"\$DM.err\"; echo \$? >> \"\$DM.rc\""
check "a second post, or Don't post after it, is refused with exit 3 and posts nothing" '[ "$(cat "$T/line.slack.rc" | tr "\n" " ")" = "3 3 " ] && [ ! -s "$T/line.slack" ] && grep -q "^already posted from slack-dm at" "$T/line.slack.err"'
RDMETA rdm 'slack_channel=CREV
slack_ts=8.2
archived=1
'
: > "$T/line.slack"; LINELIB "cmd_slack propose-line rdm 'Risk LOW; no concerns found.' >/dev/null; ( MINION_FROM=slack-dm cmd_slack post-line rdm --text 'Risk LOW, nothing to add.' >/dev/null )"
check "the owner's own wording (a thread: reply) is posted instead, even after the review was cleaned up" 'grep -qx "post|CREV|8.2|Risk LOW, nothing to add.|" "$T/line.slack" && RDM rdm thread_line_done | grep -q "^posted|"'
RDMETA rdn 'slack_channel=CREV
slack_ts=8.3
'
: > "$T/line.slack"; LINELIB "cmd_slack propose-line rdn 'x' >/dev/null; ( MINION_FROM=slack-dm cmd_slack skip-line rdn >/dev/null ); ( cmd_slack post-line rdn ) 2>/dev/null; echo \$? > \"\$DM.rc\""
check "Don't post records it, and a later post is refused" 'RDM rdn thread_line_done | grep -q "^skipped|slack-dm|" && [ "$(cat "$T/line.slack.rc")" = 3 ] && ! grep -q "^post|CREV|8.3" "$T/line.slack" && grep -q "^update|DOWN|.*|Not posted to the shared thread.$" "$T/line.slack"'
check "propose-line is only for a review in a shared thread" '! LINELIB "cmd_slack propose-line rd3 x" 2>/dev/null && ! LINELIB "cmd_slack propose-line rd2 x" 2>/dev/null'
check "the supervisor contract proposes the result line, and posts it only on approval, once" 'A=$MINION_HOME/supervisor/AGENTS.md; grep -q "minion slack propose-line <id> \"<line>\"" "$A" && grep -q "minion slack post-line <id>" "$A" && grep -q "minion slack skip-line <id>" "$A" && ! grep -q "post it with .minion slack reply" "$A"'
rm -f "$MINION_HOME/state/slack.dm"

# A merge reaches Slack as one post from minion, whatever merged it: which PR, what the
# task was, and whether PRs remain or the task is closed. The watcher's "merged" line and
# the worker's "done" after the final post still reach the supervisor, but not Slack.
mkdir -p "$T/sftask/inbox/handled" "$MINION_HOME/tasks/sf1"
printf 'id=sf1\nkind=ship\nproject=demo\nhost=local\nmode=headless\nbranch=minion/sf1\nbase=main\nworktree=%s\ntask_dir=%s\nstate=working\nsummary=Paint the button blue.\nslack_channel=C7\nslack_ts=7.1\ncreated=1\n' "$T/mswt" "$T/sftask" > "$MINION_HOME/tasks/sf1/meta"
SL() { MIRROR="$T/final.slack" LIB eval "SLACK_ENABLED=1; slack_post() { printf '%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" >> \"\$MIRROR\"; }; $1"; }
SL "handle_status_line sf1 '1 pr: $U/71 (part 1 of 3)'; handle_status_line sf1 '2 pr: $U/72 (part 2 of 3)'"
PRF 71 OPEN minion/sf1 main; PRF 72 OPEN minion/sf1.2 main; SL 'babysit_task sf1'
PRF 71 MERGED minion/sf1 main; SL 'babysit_task sf1'
check "a merge with PRs remaining posts which PR merged and what remains" '[ "$(sed -n 3p "$T/final.slack")" = "C7|7.1|*sf1*: PR #71 merged (Paint the button blue.); 1 more PR still open, and 1 more PR still to open. <$U/71>" ]'
check "... and no separate merged line in Slack, while the supervisor still gets it" '[ "$(wc -l < "$T/final.slack" | tr -d " ")" = 3 ] && grep -rq "^\[sf1\] merged: PR 1 ($U/71) was merged" "$MINION_HOME/supervisor/inbox"'
SL "handle_status_line sf1 '3 pr: $U/73 (part 3 of 3)'"; PRF 73 OPEN minion/sf1.3 main
PRF 72 MERGED minion/sf1.2 main; SL 'babysit_task sf1'
check "... the last open PR merging with one still to open says so, not task closed" '[ "$(sed -n 5p "$T/final.slack")" = "C7|7.1|*sf1*: PR #72 merged (Paint the button blue.); 1 more PR still open. <$U/72>" ]'
PRF 73 MERGED minion/sf1.3 main; SL 'babysit_task sf1'
check "the merge that finishes the task posts one final message: PR, summary, task closed, full URL" '[ "$(sed -n 6p "$T/final.slack")" = "C7|7.1|*sf1* finished: PR #73 merged (Paint the button blue.). Task closed. <$U/73>" ] && [ "$(sed -n "s/^state=//p" "$MINION_HOME/tasks/sf1/meta")" = merged ]'
SL "handle_status_line sf1 '4 done: merged $U/73'"
check "the worker's done after it goes to the supervisor only" '[ "$(wc -l < "$T/final.slack" | tr -d " ")" = 6 ] && grep -rq "^\[sf1\] done: merged $U/73" "$MINION_HOME/supervisor/inbox"'
check "the final message names a single-PR task's PR the same way" '[ "$(LIB slack_merged_text bs1 1 1)" = "*bs1* finished: PR #9 merged. Task closed. <https://github.com/example/demo/pull/9>" ]'

# Slack inbound routing (slack/bridge.py, offline): DMs count in full; elsewhere only @mentions, once
BR() { python3 -I "$ROOT/tests/bridge.py" "$@"; }
# The bridge's watchdog (fake client and clock) and the session's restart loop
check "the Slack bridge's watchdog checks quietly while connected" 'BR watchdog-steady watchdog-health-merges'
check "... reconnects with backoff after a drop, logging and recording both" 'BR watchdog-reconnects'
check "... reconnects after the machine slept, even when the socket looks open" 'BR watchdog-wake watchdog-wake-fails'
check "... gives up and exits non-zero after minutes without a connection" 'BR watchdog-gives-up'
mkdir -p "$T/fakebr/slack"
printf 'import os, sys\nf = os.path.join(os.path.dirname(sys.argv[0]), "n")\nn = int(open(f).read()) + 1 if os.path.exists(f) else 1\nopen(f, "w").write(str(n))\nsys.exit(3 if n < 3 else 0)\n' > "$T/fakebr/slack/bridge.py"
BRLOOP=$(MINION_HOME="$T/fakebr/home" MINION_ROOT="$ROOT" bash -c '. "$MINION_ROOT/lib/common.sh"; . "$MINION_ROOT/lib/slack.sh"; mkdir -p "$STATE_DIR"; MINION_ROOT=$1 SLACK_PYTHON=python3 SLACK_RESTART_SECS=0 slack_bridge_loop' _ "$T/fakebr")
check "the Slack session runs the bridge again each time it exits non-zero" 'bash -c "${BRLOOP%; exec bash -l}" >/dev/null && [ "$(cat "$T/fakebr/slack/n")" = 3 ] && [ "$(grep -c "bridge exited (3); restarting in 0s" "$T/fakebr/home/state/slack.log")" = 2 ]'
check "the Slack bridge handles every owner DM: top level and threads to the supervisor" 'BR dm-top dm-thread-unbound'
check "... a DM in a worker's thread steers it, and sup reaches the supervisor" 'BR dm-bound dm-bound-sup dm-mention-ignored-as-app-mention'
check "outside DMs, a reply in a worker's thread without a mention is ignored" 'BR bound-no-mention private-bound-no-mention mpim-no-mention channel-no-mention'
check "... a mention in a worker's thread steers it exactly once, mention stripped" 'BR bound-mention-once bound-mention-sup'
check "... a mention elsewhere reaches the supervisor exactly once" 'BR channel-mention-once mpim-mention'
check "... others, bots, edits and a bare mention are ignored" 'BR others-ignored bots-and-edits-ignored bare-mention-ignored'
check "the owner's flag reaction (default :warning:) on a bot message flags it to the supervisor with its task (thread or root) or -" 'BR flag-thread-reply flag-thread-root flag-unbound reaction-not-routed'
check "... a flag on a cleaned-up task's message names it as closed, while replies there still never reach it" 'BR flag-closed-task flag-live-task flag-prefers-live closed-not-steered'
check "... once per message; other reactions, users, removals and non-bot messages are ignored" 'BR flag-once flag-ignored'
check "in a review channel, anyone's @mention reaches the supervisor once as a review request" 'BR review-top review-message-event-ignored review-channels-parsed'
check "... a reply carries the thread root's text, so a PR link posted there is seen" 'BR review-reply-has-root review-bare-mention-reply'
check "... flattened to one bounded line" 'BR review-one-line review-capped'
check "... and nothing else from others counts: other channels, DMs, plain messages, worker threads, bots" 'BR review-other-channel-ignored review-dm-ignored review-no-mention-ignored review-bound-thread-ignored review-bots-ignored review-bare-mention-top-ignored review-off-when-unset'
check "... while the owner's messages there are handled as before" 'BR review-owner-unchanged'
POSTS="$T/thread.slack" LIB eval '. "$MINION_ROOT/lib/slack.sh"; SLACK_ENABLED=1; SLACK_BOT_TOKEN=x; slack_post() { printf "%s|%s|%s\n" "$1" "$2" "$3" >> "$POSTS"; }; cmd_slack thread ms1 D9:5.5 >/dev/null; cmd_slack thread ms1 C1:111.2 >/dev/null; cmd_slack thread rq1 CREV:8.1 >/dev/null; cmd_slack thread rq2 D3:8.1 >/dev/null'
check "binding a worker to a DM thread says replies there go to the worker" 'sed -n 1p "$T/thread.slack" | grep -q "^D9|5.5|Started \*ms1\*.*replies here go to the worker (start with .sup . to reach the supervisor)"'
check "... and in a channel, that a reply must @mention the bot to steer it" 'sed -n 2p "$T/thread.slack" | grep -q "^C1|111.2|.*to steer the worker, reply here and @mention me.*replies without the mention are ignored" && [ "$(sed -n "s/^slack_channel=//p" "$MINION_HOME/tasks/ms1/meta")" = C1 ]'
check "a review bound in a shared channel says only that it started and a result will follow" '[ "$(sed -n 3p "$T/thread.slack")" = "CREV|8.1|Started reviewing https://github.com/example/demo/pull/5. A short result will follow in this thread." ]'
check "... in the user's DM it gets the usual start message" 'sed -n 4p "$T/thread.slack" | grep -q "^D3|8.1|Started \*rq2\* (review, demo).*replies here go to the worker"'
check "the Slack bridge takes a review's post: answer in the user's DM thread straight to the worker" 'BR review-dm-answer'
check "... and a quiet review's shared thread obeys only the owner's @mention" 'BR review-quiet-thread'
check "the Slack bridge sends a review's post: answer through minion decide, from the DM or the shared thread" 'BR review-post-decides review-dm-thread'
check "a review card's Post selected / Post all / Post none buttons answer through minion decide for that card's question" 'BR card-post-selected card-post-all card-post-none'
check "... nothing ticked sends nothing; others' presses, checkboxes and other buttons are not answers" 'BR card-nothing-ticked card-others-ignored'
check "a proposed result line's buttons, and a thread: reply in a review's DM thread, post it through minion (cleaned-up reviews too)" 'BR line-buttons line-thread-reply'

# Workers' instructions are standing instructions on every launch and turn (they hold after compaction)
printf 'Rule one.\nSay "hi" & stop.\n' > "$T/brief.md"
LIB agent_headless_env claude U sonnet go "$T/brief.md" > "$T/hl.claude"
check "headless Claude turns carry the brief as appended system prompt" '[ "$(grep -c -- "--append-system-prompt-file" "$T/hl.claude")" = 3 ]'
LIB agent_headless_env codex U "" go "$T/brief.md" > "$T/hl.codex"
check "headless Codex turns carry it as developer instructions, read when the turn runs" '(. "$T/hl.codex"; eval "set -- $HL_NEXT"; for a in "$@"; do case "$a" in developer_instructions=*) [ "$a" = "developer_instructions=$(jq -Rs . < "$T/brief.md")" ] && exit 0 ;; esac; done; exit 1)'
check "interactive workers get it too" 'LIB eval "AGENT_BRIEF_FILE=$T/brief.md agent_launch_cmd claude U x go" | grep -q -- "--append-system-prompt-file"'
check "the supervisor does not" '! LIB agent_start_cmd auto claude U "" a b | grep -q -- "append-system-prompt"'

# Review workers may post their review: Claude gets allow rules scoped to the PR (the auto-mode classifier can't refuse it)
SETTINGS() {  # <launch command>: print its --settings JSON
  eval "set -- $1"; while [ $# -gt 0 ]; do [ "$1" = --settings ] && { printf '%s' "$2"; return; }; shift; done
}
for k in ship research review; do
  mkdir -p "$MINION_HOME/tasks/pp$k" "$T/pptask$k"
  printf 'id=pp%s\nkind=%s\nproject=demo\nhost=local\nagent=claude\nmode=interactive\nsession_uuid=U\nworktree=%s\ntask_dir=%s\nstate=working\ncreated=1\n' "$k" "$k" "$T" "$T/pptask$k" > "$MINION_HOME/tasks/pp$k/meta"
done
echo "review_pr=https://github.com/owner/repo/pull/123" >> "$MINION_HOME/tasks/ppreview/meta"
sed 's/^mode=interactive$/mode=headless/' "$MINION_HOME/tasks/ppreview/meta" > "$T/pphl.meta"
mkdir -p "$MINION_HOME/tasks/pphl"; sed 's/^id=ppreview$/id=pphl/' "$T/pphl.meta" > "$MINION_HOME/tasks/pphl/meta"
PPOUT="$T/pp.out" LIB eval '
  agent_trust() { :; }; host_write() { if [ "${2##*/}" = runner.env ]; then cat >> "$PPOUT.hl"; else cat >/dev/null; fi; }
  host_run() { cat >/dev/null; printf "%s\n" "$5" > "$PPOUT.$2"; }
  for k in ship research review hl; do start_worker_session pp$k fresh; done'
check "a Claude review worker starts with allow rules for posting a COMMENT review and replies on its PR only" 'S=$(SETTINGS "$(sed "s/; printf .*//" "$T/pp.out.minion-ppreview")"); printf "%s" "$S" | python3 -c "import json,sys; d=json.load(sys.stdin); a=d[\"permissions\"][\"allow\"]; assert d[\"editorMode\"]==\"normal\"; assert \"Bash(gh api repos/owner/repo/pulls/123/reviews *)\" in a; assert \"Bash(gh api -X POST repos/owner/repo/pulls/123/reviews *)\" in a; assert \"Bash(gh api repos/owner/repo/pulls/123/comments/*/replies *)\" in a; assert \"Bash(gh pr review https://github.com/owner/repo/pull/123 --comment *)\" in a; assert \"Bash(gh pr comment https://github.com/owner/repo/pull/123 *)\" in a; assert \"Edit(/$T/pptaskreview/review-*.json)\" in a; assert \"Edit(/$T/pptaskreview/findings.json)\" in a; assert all(\"pulls/123\" in r or \"pull/123\" in r or r.startswith(\"Edit(\") for r in a)"'
check "... nothing broader: no blanket gh rule, no approve or request-changes" 'SETTINGS "$(sed "s/; printf .*//" "$T/pp.out.minion-ppreview")" | python3 -c "import json,sys; a=json.load(sys.stdin)[\"permissions\"][\"allow\"]; assert len(a)==10; assert not any(r in (\"Bash(gh *)\", \"Bash(gh api *)\", \"Bash(gh pr *)\") or \"approve\" in r or \"request\" in r for r in a)"'
check "... headless review turns (and take-over) carry them too" '(. "$T/pp.out.hl"; for c in "$HL_FIRST" "$HL_NEXT" "$HL_TAKE"; do SETTINGS "$c" | grep -q "pulls/123/reviews" || exit 1; done)'
check "ship and research workers get no allow rules" '[ -s "$T/pp.out.minion-ppresearch" ] && ! grep -q permissions "$T/pp.out.minion-ppship" && ! grep -q permissions "$T/pp.out.minion-ppresearch" && grep -q editorMode "$T/pp.out.minion-ppship"'
check "with AGENT_VIM=1 a review worker still gets its allow rules" 'LIB eval "AGENT_VIM=1 AGENT_REVIEW_PR=https://github.com/owner/repo/pull/123 agent_launch_cmd claude U x go" > "$T/pp.vim"; SETTINGS "$(cat "$T/pp.vim")" | grep -q "pulls/123/reviews" && ! grep -q editorMode "$T/pp.vim"'
check "the review brief says posting is authorized, as a COMMENT, and how to report a refused post" 'grep -q "^\*\*Posting is authorized.\*\*" "$ROOT/templates/dod-review.md" && grep -q "never APPROVE or REQUEST_CHANGES" "$ROOT/templates/dod-review.md" && grep -q "posting the review was refused by .*the review is ready in {{TASK_DIR}}/review-<k>.json" "$ROOT/templates/dod-review.md"'

# The PR limit, and PRs from someone else's branch
mkdir -p "$T/cptask/inbox/handled" "$MINION_HOME/tasks/cp1"
printf 'id=cp1\nkind=ship\nproject=demo\nhost=local\nmode=headless\nbranch=minion/cp1\nbase=main\nworktree=%s\ntask_dir=%s\nstate=working\ncreated=1\n' "$T/mswt" "$T/cptask" > "$MINION_HOME/tasks/cp1/meta"
for k in 41 42 43 44 45 46; do LIB handle_status_line cp1 "$k pr: $U/$k"; done
check "a task follows at most MAX_PRS PRs" '[ "$(LIB pr_count cp1)" = 5 ] && grep -rq "not following $U/46: this task already has 5 PRs" "$MINION_HOME/supervisor/inbox"'
PRF 41 OPEN someone/else main; for k in 42 43 44 45; do PRF $k OPEN "minion/cp1.$((k - 40))" main; done
LIB babysit_task cp1
check "a PR from a branch that isn't the task's is not followed" 'grep -q "^pr1_state=FOREIGN$" "$MINION_HOME/tasks/cp1/meta" && cat "$T/cptask/inbox/"*.msg | grep -q "not following $U/41"'
check "and cannot be merged with minion merge" 'PATH="$T/ghbin:$PATH" "$M" merge cp1 --pr 1 --approved "yes" 2>&1 | grep -q "not one of cp1.s branches"'
mkdir -p "$T/nmtask/inbox/handled" "$MINION_HOME/tasks/nm1"
printf 'id=nm1\nkind=ship\nproject=demo\nhost=local\nmode=headless\nbranch=minion/nm1\nbase=main\nworktree=%s\ntask_dir=%s\nstate=working\ncreated=1\n' "$T/mswt" "$T/nmtask" > "$MINION_HOME/tasks/nm1/meta"
LIB handle_status_line nm1 "1 pr: $U/51"
jq -n --arg h "$(git -C "$T/mswt" rev-parse HEAD)" '{state: "OPEN", isDraft: false, mergeable: "MERGEABLE", reviewDecision: "", headRefOid: $h, headRefName: "someone/ticket-51", baseRefName: "main", statusCheckRollup: [], comments: [], reviews: []}' > "$T/pr-51.json"
LIB babysit_task nm1
check "a PR under the project's own branch name is followed when its commits are the worker's" 'grep -q "^pr1_state=OPEN$" "$MINION_HOME/tasks/nm1/meta" && grep -q "^pr1_branch=someone/ticket-51$" "$MINION_HOME/tasks/nm1/meta"'
check "and can be merged with the user's approval" 'PATH="$T/ghbin:$PATH" "$M" merge nm1 --approved "yes" >/dev/null && grep -q "^$U/51$" "$T/merged"'

check "... the flag reaction is SLACK_FLAG_EMOJI (colons optional), and only that one counts" 'BR flag-emoji-default flag-emoji-configured flag-emoji-from-env flag-ignored'
check "the config template sets SLACK_FLAG_EMOJI=warning" 'grep -q "^SLACK_FLAG_EMOJI=warning " "$MINION_HOME/config"'

# minion home: export, import, move and the moved guard. Each side has its own
# user home (HOME), minion home and tmux server, so nothing here reaches the homes above.
V="$T/mv"; mkdir -p "$V/u1" "$V/u2" "$V/tmux" "$V/cbin"
cat > "$V/cbin/coder" <<EOF
#!/bin/sh
[ "\$1" = ssh ] || exit 1
ws=\$2; shift 3
mkdir -p "$V/ws-\$ws"; HOME="$V/ws-\$ws" exec sh -c "\$*"
EOF
cat > "$V/cbin/ssh" <<EOF
#!/bin/sh
echo "ssh \$1" >> "$V/ssh.log"; exit 1
EOF
chmod +x "$V/cbin/coder" "$V/cbin/ssh"
MV() { PATH="$V/cbin:$PATH" HOME="$V/u1" MINION_HOME="$V/old" TMUX_TMPDIR="$V/tmux" CODER_WORKSPACE_NAME= "$M" "$@"; }
MV2() { PATH="$V/cbin:$PATH" HOME="$V/u2" MINION_HOME="$V/new" TMUX_TMPDIR="$V/tmux" CODER_WORKSPACE_NAME=hcws "$M" "$@"; }
O="$V/old"
MV init >/dev/null
printf 'SLACK_PYTHON=%s/venv/bin/python3\n' "$V/u1" >> "$O/config"
echo 'SLACK_BOT_TOKEN=xoxb-moving' >> "$O/secrets"
MV host add hc coder:hcws >/dev/null; MV host add other coder:ows >/dev/null
MV project add app "file://$T/origin.git" hc >/dev/null
MV project add mine "file://$T/origin.git" - - "clone=$V/u1/src/mine" >/dev/null
echo "- remember the move" >> "$O/supervisor/notes.md"
echo unread > "$O/supervisor/inbox/1.msg"; echo old > "$O/supervisor/inbox/handled/0.msg"
echo sup-uuid-1 > "$O/state/supervisor.uuid"; echo D123 > "$O/state/slack.dm"; echo x > "$O/state/minion.log"
OP=$(cd "$O" && pwd -P)
TR="$V/u1/.claude/projects/$(echo "$OP/supervisor" | sed 's/[^a-zA-Z0-9]/-/g')"
mkdir -p "$TR"; echo '{"conversation":1}' > "$TR/sup-uuid-1.jsonl"
mkt() {  # <id> <kind> <host> <state> [worktree root]
  mkdir -p "$O/tasks/$1"
  printf 'id=%s\nkind=%s\nproject=app\nhost=%s\nstate=%s\nworktree=%s/worktrees/%s\ntask_dir=%s/tasks/%s\nbranch=minion/%s\ncreated=1\n' \
    "$1" "$2" "$3" "$4" "${5:-$OP/host}" "$1" "${5:-$OP/host}" "$1" "$1" > "$O/tasks/$1/meta"
}
mkt r1 research local done; mkdir -p "$OP/host/tasks/r1"; echo "R1 REPORT" > "$OP/host/tasks/r1/report.md"; echo "<p>r1</p>" > "$OP/host/tasks/r1/report.html"
mkt l1 ship local working
mkt h1 ship hc pr /home/coder/.minion-host
mkt o1 ship other working /home/coder/.minion-host
mkdir -p "$OP/host/worktrees/l1"; echo junk > "$OP/host/worktrees/l1/file"

MV home export --out "$V/b.tgz" > "$V/exp.1" 2>&1; rc=$?
check "home export refuses while a worker on this machine is unfinished" '[ $rc = 1 ] && [ ! -e "$V/b.tgz" ] && grep -q "l1: its worker runs on this machine and cannot move" "$V/exp.1"'
check "and says which workers keep running elsewhere" 'grep -q "h1: runs on hc and keeps running" "$V/exp.1" && grep -q "o1: runs on other and keeps running" "$V/exp.1"'
printf 'state=done\n' >> "$O/tasks/l1/meta"
MV home export --out "$V/b.tgz" > "$V/exp.2" 2>&1; rc=$?
check "home export writes a private bundle and warns that it holds secrets" '[ $rc = 0 ] && [ "$(ls -l "$V/b.tgz" | cut -c1-10)" = "-rw-------" ] && grep -q "it holds your secrets" "$V/exp.2"'
mkdir -p "$V/look"; tar -xzf "$V/b.tgz" -C "$V/look" 2>/dev/null; L="$V/look/minion-home"
check "the bundle has the settings, the supervisor's notes and conversation, and the reports" 'grep -q xoxb-moving "$L/home/secrets" && grep -q "remember the move" "$L/home/supervisor/notes.md" && [ -f "$L/home/supervisor/inbox/1.msg" ] && grep -q R1 "$L/home/tasks/r1/report.md" && [ -f "$L/home/tasks/r1/report.html" ] && [ -f "$L/conversation/sup-uuid-1.jsonl" ] && grep -q D123 "$L/home/state/slack.dm"'
check "but no worktrees, clones, handled messages or logs" '[ ! -e "$L/home/host" ] && [ ! -e "$L/home/supervisor/inbox/handled" ] && [ ! -e "$L/home/state/minion.log" ] && ! grep -rq junk "$L"'
check "home export refuses to overwrite a file" '! MV home export --out "$V/b.tgz" >/dev/null 2>&1'

mkdir -p "$V/u2/.minion-host/projects/app/.git"
MV2 init >/dev/null   # an empty home, as install.sh leaves it
MV2 home import "$V/b.tgz" > "$V/imp.1" 2>&1; rc=$?
N="$V/new"; NP=$(cd "$N" && pwd -P)
check "home import unpacks over an empty home" '[ $rc = 0 ] && grep -q "imported the minion home" "$V/imp.1" && grep -q xoxb-moving "$N/secrets" && [ "$(ls -l "$N/secrets" | cut -c1-10)" = "-rw-------" ] && grep -q "remember the move" "$N/supervisor/notes.md" && [ -f "$N/supervisor/AGENTS.md" ]'
check "the Coder workspace it runs in becomes local: its tasks, projects and host entry" 'grep -q "^host=local$" "$N/tasks/h1/meta" && grep -q "^worktree=/home/coder/.minion-host/worktrees/h1$" "$N/tasks/h1/meta" && ! grep -q "^hc " "$N/hosts.conf" && grep -q "^other coder:ows$" "$N/hosts.conf" && grep -q "host hc is this machine now" "$V/imp.1"'
check "its project reuses minion's clone that is already there" 'grep -q "^app file://.* - - clone=~/.minion-host/projects/app$" "$N/projects.conf"'
check "a task from the old machine gets this home's paths" 'grep -q "^task_dir=$NP/host/tasks/r1$" "$N/tasks/r1/meta" && grep -q "^worktree=$NP/host/worktrees/r1$" "$N/tasks/r1/meta" && grep -q "^moved_from=$(uname -n)$" "$N/tasks/r1/meta" && grep -q "^host=other$" "$N/tasks/o1/meta" && ! grep -q "^moved_from=" "$N/tasks/o1/meta"'
check "a finished research report reads on the new machine" 'MV2 report r1 | grep -q "R1 REPORT" && [ "$(MV2 report r1 --html)" = "$N/tasks/r1/report.html" ]'
check "the supervisor's conversation is placed where Claude looks for it" '[ -f "$V/u2/.claude/projects/$(echo "$NP/supervisor" | sed "s/[^a-zA-Z0-9]/-/g")/sup-uuid-1.jsonl" ] && grep -q "^sup-uuid-1$" "$N/state/supervisor.uuid" && grep -q "resumes its conversation" "$V/imp.1"'
check "home import lists what to fix by hand" 'grep -q "project mine: no checkout at $V/u2/src/mine" "$V/imp.1" && grep -q "config: settings still name paths on .*SLACK_PYTHON" "$V/imp.1"'
check "home status says where the home came from" 'MV2 home status | grep -q "it moved here from $(uname -n)"'
MV2 home import "$V/b.tgz" > "$V/imp.2" 2>&1; rc=$?
check "home import refuses to replace a home in use" '[ $rc = 1 ] && grep -q "add --force to replace it" "$V/imp.2"'
check "with --force it keeps the old one aside" 'MV2 home import "$V/b.tgz" --force > "$V/imp.3" 2>&1 && ls -d "$N".replaced-* >/dev/null 2>&1 && grep -q "is kept in $N.replaced-" "$V/imp.3"'
check "home import refuses a host that is not in the bundle" 'MV2 home import "$V/b.tgz" --force --this-host nosuch 2>&1 | grep -q "has no host nosuch"'
check "home import refuses a file that is not a bundle" 'echo no > "$V/junk.tgz"; ! MV2 home import "$V/junk.tgz" --force >/dev/null 2>&1'

check "home move --dry-run lists the steps and changes nothing" 'MV home move hc --dry-run > "$V/dry" 2>&1 && grep -q "import it there: minion home import --this-host hc" "$V/dry" && [ ! -e "$O/state/moved-to" ]'
MV home move hc --minion "$M" --remote-home "$V/ws-hcws/mh" > "$V/move.1" 2>&1; rc=$?
check "home move copies and imports the home over coder ssh" '[ $rc = 0 ] && grep -q "remember the move" "$V/ws-hcws/mh/supervisor/notes.md" && grep -q "^host=local$" "$V/ws-hcws/mh/tasks/h1/meta" && ! ls "$V/ws-hcws"/.minion-import-* >/dev/null 2>&1'
check "and marks this home as moved" 'grep -q "^hc$" "$O/state/moved-to" && grep -q "moved: this home now runs on hc" "$V/move.1" && MV home status | grep -q "this home moved to hc"'
check "minion up refuses to start a moved home" '! MV up > "$V/up.1" 2>&1 && grep -q "this minion home moved to hc" "$V/up.1" && ! TMUX_TMPDIR="$V/tmux" tmux has-session -t minion-watch 2>/dev/null'
check "minion doctor warns about it" 'MV doctor local 2>&1 | grep -q "WARN  this home moved to hc"'
check "home move refuses a home that already moved" 'MV home move hc --minion "$M" 2>&1 | grep -q "already moved to hc"'
check "home claim makes it active here again" 'MV home claim | grep -q "active here again" && [ ! -e "$O/state/moved-to" ]'
MV home move hc --minion "$M" --remote-home "$V/ws-hcws/mh" > "$V/move.2" 2>&1; rc=$?
check "a failed import leaves this home active" '[ $rc = 1 ] && grep -q "add --force to replace it" "$V/move.2" && grep -q "the import on hc failed" "$V/move.2" && [ ! -e "$O/state/moved-to" ]'
check "home move stops before anything when minion is missing there" '! MV home move nosuchssh --minion "$M" > "$V/move.3" 2>&1 && grep -q "cannot run" "$V/move.3" && grep -q "^ssh nosuchssh$" "$V/ssh.log"'

printf 'SLACK_ENABLED=1\nSLACK_OWNER_ID=U1\nSLACK_PYTHON=%s\n' "$V/nopython" >> "$O/config"; echo 'SLACK_APP_TOKEN=xapp-1' >> "$O/secrets"
check "minion up checks the Slack bridge's python before starting anything" '! MV up > "$V/up.2" 2>&1 && grep -q "cannot import slack_sdk" "$V/up.2" && ! TMUX_TMPDIR="$V/tmux" tmux has-session -t minion-supervisor 2>/dev/null'
check "so does minion doctor" 'MV doctor local 2>&1 | grep -q "FAIL  Slack is enabled but $V/nopython cannot import slack_sdk"'
check "minion up rejects unknown options" 'MV up --bogus 2>&1 | grep -q "usage: minion up"'
# The bridge's health (state/slack.health, written by its watchdog) in doctor and status
check "minion doctor says when the Slack bridge is not running" 'MV doctor local 2>&1 | grep -q "WARN  the Slack bridge is not running"'
TMUX_TMPDIR="$V/tmux" tmux new-session -d -s minion-slack "sleep 600"
NOW=$(date +%s)
printf 'state=connected\nchecked=%s\nlast_connected=%s\n' "$NOW" $((NOW - 600)) > "$O/state/slack.health"
check "minion doctor shows a connected bridge" 'MV doctor local 2>&1 | grep -q "ok    the Slack bridge is connected (for 10m)"'
check "minion status says nothing about a healthy bridge" '! MV status 2>&1 | grep -q "Slack bridge"'
printf 'state=disconnected\nchecked=%s\nlast_connected=%s\nlast_disconnect=%s\n' "$NOW" $((NOW - 600)) $((NOW - 180)) > "$O/state/slack.health"
check "minion doctor fails a disconnected bridge" 'MV doctor local 2>&1 | grep -q "FAIL  the Slack bridge is disconnected (for 3m; last connected 10m ago)"'
check "minion status shows it too" 'MV status 2>&1 | grep -q "^the Slack bridge is disconnected (for 3m"'
printf 'state=connected\nchecked=%s\nlast_connected=%s\n' $((NOW - 600)) $((NOW - 900)) > "$O/state/slack.health"
check "minion doctor doubts a bridge that stopped checking in" 'MV doctor local 2>&1 | grep -q "WARN  the Slack bridge last checked its connection 10m ago"'
TMUX_TMPDIR="$V/tmux" tmux kill-session -t minion-slack 2>/dev/null; rm -f "$O/state/slack.health"

WS() { PATH="$V/cbin:$PATH" HOME="$V/ws-hcws" MINION_HOME="$V/ws-hcws/mh" TMUX_TMPDIR="$V/tmux" CODER_WORKSPACE_NAME=hcws "$M" "$@"; }
WS home export --moving-to laptop --out "$V/back.tgz" > "$V/back.1" 2>&1; rc=$?
check "on a Coder workspace, its own workers don't hold up a move: they stay reachable" '[ $rc = 0 ] && grep -q "h1: runs on this Coder workspace (hcws) and keeps running" "$V/back.1"'
check "home export --moving-to marks the home as moved" 'grep -q "^laptop$" "$V/ws-hcws/mh/state/moved-to" && ! WS up >/dev/null 2>&1'
MV home import "$V/back.tgz" --force > "$V/back.2" 2>&1; rc=$?
check "moving back makes that workspace a host again, with its tasks on it" '[ $rc = 0 ] && grep -q "^hcws coder:hcws$" "$O/hosts.conf" && grep -q "^host=hcws$" "$O/tasks/h1/meta" && grep -q "^worktree=/home/coder/.minion-host/worktrees/h1$" "$O/tasks/h1/meta" && grep -q "is host hcws here" "$V/back.2"'
check "and lists the projects that now default to this machine" 'grep -q "projects app mine ran their workers on hcws" "$V/back.2" && [ ! -e "$O/state/moved-to" ]'
mkdir -p "$V/py"; ln -s "$(python3 -c 'import sys; print(sys.executable)')" "$V/py/python3"
check "new_uuid works without uuidgen" 'LIB eval "PATH=$V/py; new_uuid" | grep -qE "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"'
mkdir -p "$V/rl/a"; ln -s "$(python3 -c 'import os, sys; print(os.path.relpath(os.path.realpath(sys.argv[1]), os.path.realpath(sys.argv[2])))' "$M" "$V/rl/a")" "$V/rl/a/minion"
check "minion runs through a relative link" 'MINION_HOME="$V/old" "$V/rl/a/minion" home status | grep -q "active on this machine"'

# install.sh: links bin/minion, runs init in its own home, and is safe to re-run
mkdir -p "$T/istub"; printf '#!/bin/sh\nexit 0\n' > "$T/istub/claude"; chmod +x "$T/istub/claude"
INST() { MINION_HOME="$T/ihome" PATH="$T/istub:$PATH" "$ROOT/install.sh" "$@"; }
INST --bin-dir "$T/ibin" > "$T/install.1" 2>&1; rc=$?
check "install.sh links minion onto a bin folder and creates the home" '[ $rc = 0 ] && [ "$(readlink "$T/ibin/minion")" = "$ROOT/bin/minion" ] && [ -f "$T/ihome/config" ] && [ -f "$T/ihome/supervisor/AGENTS.md" ]'
check "the linked command runs minion from the repo" 'MINION_HOME="$T/ihome" "$T/ibin/minion" projects | grep -q "no projects"'
check "install.sh says when the bin folder is not on PATH" 'grep -q "$T/ibin is not on your PATH" "$T/install.1"'
echo "# kept-by-reinstall" >> "$T/ihome/config"
INST --bin-dir "$T/ibin" > "$T/install.2" 2>&1; rc=$?
check "install.sh re-runs cleanly and keeps the link and settings" '[ $rc = 0 ] && grep -q "already links to" "$T/install.2" && grep -q "^# kept-by-reinstall$" "$T/ihome/config"'
mkdir -p "$T/ibin2"; echo mine > "$T/ibin2/minion"
INST --bin-dir "$T/ibin2" > "$T/install.3" 2>&1; rc=$?
check "install.sh leaves an existing minion that isn't its link alone and fails" '[ $rc = 1 ] && [ "$(cat "$T/ibin2/minion")" = mine ] && grep -q "already exists and is not a link" "$T/install.3"'

finish
