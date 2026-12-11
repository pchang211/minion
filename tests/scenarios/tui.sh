#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

"$M" up >/dev/null
"$M" spawn t5 --kind ship --project demo2 --model m-flag --task "Try closing this worker" >/dev/null
wait_for 15 'grep -q "\[t5\] needs-decision" "$MINION_HOME/sup-received.log" 2>/dev/null'

# terminal UI: refuses without a terminal, pure helpers, and a run in a tmux pane
check "tui needs a terminal" '"$M" tui > "$T/tui.out" 2>&1 </dev/null; [ $? != 0 ] && grep -q "minion tui needs a terminal" "$T/tui.out"'
tmux new-session -d -s tuitest -x 120 -y 30 "$(printf '%q ' "$M") tui"
wait_for 10 'tmux capture-pane -p -t tuitest 2>/dev/null | grep -q "^minion · .* task(s), "'
check "tui lists the supervisor and tasks, local ones with 💻 and their kind's badge" 'tmux capture-pane -p -t tuitest | grep -q "^ supervisor" && tmux capture-pane -p -t tuitest | grep -qE "^ (💻 🚢 |L  sh )t5 "'
wait_for 10 'tmux capture-pane -p -t tuitest | grep -q "SUPERVISOR_AGENT)"'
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
wait_for 10 'tmux capture-pane -p -t tuiwide | grep -q "paused: I 🔬 looked"'
tmux capture-pane -p -t tuiwide > "$T/tui-wide.screen"
check "tui wraps long lines with wide characters inside the detail pane" 'python3 -I "$ROOT/tests/columns.py" "$T/tui-wide.screen" │ 34 && [ "$(sed -n "2,29p" "$T/tui-wide.screen" | grep -vc "│")" = 0 ] && grep -q "│ Summary:  日本語" "$T/tui-wide.screen" && grep -q "paused: I 🔬 looked" "$T/tui-wide.screen"'
tmux send-keys -t tuiwide Down
wait_for 10 'tmux capture-pane -p -t tuiwide | grep -q "│  TAKEN OVER · 3 messages waiting"'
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
touch "$T/editor.fail"; N=$(grep -c "supervisor <- tui:" "$MINION_HOME/state/minion.log")
tmux send-keys -t tuimsg m
wait_for 5 'tmux capture-pane -p -t tuimsg | grep -q "cancelled"'
check "tui m cancels when the editor fails" 'tmux capture-pane -p -t tuimsg | grep -q "cancelled" && [ "$(grep -c "supervisor <- tui:" "$MINION_HOME/state/minion.log")" = "$N" ]'
tmux send-keys -t tuimsg q
wait_for 10 '! tmux has-session -t tuimsg 2>/dev/null'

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
wait_for 5 '! tmux capture-pane -p -t tuiclose | grep -q "Close t5?"'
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

spawn_headless h1 --task "Follow a transcript"
"$M" send h1 followed >/dev/null
wait_for 15 'idle h1 done'
H1T="$MINION_HOME/host/tasks/h1/transcript.jsonl"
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

# v prints the full report URL as visible text and as the OSC 8 destination.
"$M" spawn rpt --kind research --project demo --task "What is the answer?" >/dev/null
wait_for 15 'grep -q "\[rpt\] done" "$MINION_HOME/sup-received.log"'
printf 'WEB_PORT=18787\n' >> "$MINION_HOME/config"
report_link_pane() {
  local i log="$T/report-$1.tty"
  tmux new-session -d -s tuireport -x 100 -y 24 "$(printf '%q ' "$M") tui"
  wait_for 10 'tmux capture-pane -p -t tuireport | grep -q "rpt "'
  i=$("$M" status --json | jq 'map(.id) | index("rpt")')
  for _ in $(seq 0 "$i"); do tmux send-keys -t tuireport j; done
  wait_for 10 'tmux capture-pane -p -t tuireport | grep -q "v show link"'
  tmux pipe-pane -t tuireport "cat > $(printf '%q' "$log")"
  tmux send-keys -t tuireport v
  wait_for 5 'grep -q "Press Enter to go back" "$log" 2>/dev/null'
}
report_link_visible() {
  local url=$1 log=$2
  tmux capture-pane -p -J -t tuireport | grep -Fxq "$url" &&
    grep -Fq "$(printf '\033]8;;%s\033\\%s\033]8;;\033\\' "$url" "$url")" "$log"
}
report_link_pane default
check "tui v shows a clickable and copyable report URL using WEB_PORT" 'report_link_visible http://127.0.0.1:18787/report/rpt "$T/report-default.tty"'
tmux send-keys -t tuireport Enter
wait_for 5 'tmux capture-pane -p -t tuireport | grep -q "v show link"'
check "tui Enter returns from the report link to the selected research task" 'tmux capture-pane -p -t tuireport | grep -q "v show link"'
tmux send-keys -t tuireport d
wait_for 5 'tmux capture-pane -p -t tuireport | grep -q "saved .*rpt-report.md"'
check "tui d still saves the markdown report" 'grep -q "Answer: 42" "$HOME/Downloads/rpt-report.md"'
tmux send-keys -t tuireport q
wait_for 10 '! tmux has-session -t tuireport 2>/dev/null'
printf 'WEB_BASE_URL="https://minion.example.test:9443/"\n' >> "$MINION_HOME/config"
report_link_pane custom
check "tui v honors a custom browser origin without exposing sign-in details" 'report_link_visible https://minion.example.test:9443/report/rpt "$T/report-custom.tty"'
tmux kill-session -t tuireport

finish
