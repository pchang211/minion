#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

"$M" up >/dev/null
"$M" spawn t1 --kind ship --project demo --task "Interactive worker" >/dev/null

# headless workers: one turn per message, take-over, restart mid-turn
"$M" spawn h1 --kind ship --project demo --mode headless --agent "$H" --task "Make it blue" >/dev/null
wait_for 15 'idle h1 needs-decision && turn_finished h1 1'
check "an agent flag records no model when the config's is for another agent" 'grep -qx agent_from=flag "$MINION_HOME/tasks/h1/meta" && grep -qx model_from=default "$MINION_HOME/tasks/h1/meta" && grep -qx model= "$MINION_HOME/tasks/h1/meta"'
check "headless first turn ran with the headless brief" '[ "$(HS h1)" = needs-decision ] && grep -q "^# Messages" "$MINION_HOME/tasks/h1/brief.md"'
check "the headless brief says never to end a turn waiting on a background job" 'grep -q "^You are headless: each message is one turn. Never end a turn waiting on a background job, Monitor or notification; nothing will wake you. Run long commands in the foreground with a timeout" "$MINION_HOME/tasks/h1/brief.md" && ! grep -q "You are headless" "$MINION_HOME/tasks/t1/brief.md"'
check "headless pane is a live view of the turns" '"$M" peek h1 30 | grep -q "turn 1"'
check "attach --print offers take-over" '"$M" attach h1 --print | grep -q "minion take h1"'
"$M" send h1 "blue" >/dev/null
wait_for 15 'turn_finished h1 2 && grep -q "\[h1\] done: answer was blue" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "a message runs the next turn" 'grep -q "\[h1\] done: answer was blue" "$MINION_HOME/sup-received.log"'
check "delivered messages are acknowledged" '[ -z "$(ls "$MINION_HOME/host/tasks/h1/inbox/"*.msg 2>/dev/null)" ]'
"$M" send h1 "silent" >/dev/null; "$M" status > "$T/revive.status"
check "a message to a finished worker marks it working again" 'grep -qE "^h1 .* working +[0-9]+m" "$T/revive.status" && grep -A1 "done: answer was blue" "$MINION_HOME/host/tasks/h1/status" | grep -q "working: new message after done"'
wait_for 15 'turn_finished h1 3 && grep -q "\[h1\] paused: turn ended without a status report" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "a turn that ends while still working is flagged" 'grep -q "\[h1\] paused: turn ended without a status report. Last reply: .*stopped without reporting" "$MINION_HOME/sup-received.log"'
"$M" take h1 --print > "$T/take.out" 2>&1
check "take switches to an interactive session" 'grep -q "tmux attach -t=minion-h1$" "$T/take.out" && "$M" peek h1 10 | grep -q "fake interactive session"'
# Acknowledge a key in the still-interactive agent after sending the message.
H1T="$MINION_HOME/host/tasks/h1"
"$M" send h1 "green" > "$T/send.taken"
tmux send-keys -t =minion-h1: test-takeover-probe Enter
wait_for 10 '[ -f "$H1T/fake-takeover-probe" ]'
check "messages wait while taken over" '[ -f "$H1T/fake-takeover-probe" ] && [ "$(cat "$H1T/hl.turns")" = 3 ] && [ -n "$(ls "$H1T/inbox/"*.msg 2>/dev/null)" ]'
check "send to a taken-over worker says it is queued and until when" 'grep -q "^queued for h1: it is taken over, so 1 message waits in its inbox until the user exits its session (/exit or Ctrl-D in the agent) or runs: minion release h1$" "$T/send.taken"'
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
sleeping_turn() {
  local turn
  turn=$(cat "$H1T/hl.turns") &&
    [ "$(cat "$H1T/hl.turn")" = running ] && [ -s "$H1T/hl.pid" ] && [ -f "$H1T/fake-sleeping-$turn" ]
}
"$M" send h1 "sleep" >/dev/null
wait_for 10 sleeping_turn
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
wait_for 10 sleeping_turn
touch "$MINION_HOME/host/tasks/h1/takeover"   # what `minion take` does while it waits for the turn
check "status shows a take-over still waiting for the turn" '"$M" status h1 | grep -qx mode=take-pending && "$M" status | grep -qE "^h1 .* take-pending "'
check "release cancels a take-over still waiting for the turn" '"$M" release h1 | grep -q "cancelled the pending take-over" && [ ! -e "$MINION_HOME/host/tasks/h1/takeover" ]'
wait_for 10 sleeping_turn
tmux kill-session -t minion-h1
wait_for 20 'grep -q "working: resumed after restart" "$MINION_HOME/host/tasks/h1/status"'
check "a turn cut off by a restart is resumed" 'grep -q "working: resumed after restart" "$MINION_HOME/host/tasks/h1/status"'

# following a headless worker's output on the terminal and as JSON
wait_for 10 '[ "$(cat "$MINION_HOME/host/tasks/h1/hl.turn" 2>/dev/null)" = idle ]'
"$M" tail h1 --no-follow --all > "$T/tail.txt"
check "tail shows turns, the messages that started them, and replies" 'grep -q "── turn 2 ·" "$T/tail.txt" && grep -q "^→ \[minion message\] 1 new message(s) for you.*--- message .* --- blue" "$T/tail.txt"'
check "tail shows take-over and hand-back" 'grep -q "── taken over at" "$T/tail.txt" && grep -q "── handed back at" "$T/tail.txt"'
check "tail -n limits history" '[ "$("$M" tail h1 --no-follow -n 2 | grep -c .)" -le 4 ]'
check "tail --json gives one event per line" '"$M" tail h1 --no-follow --all --json | jq -se "length > 3 and all(.[]; has(\"k\"))" >/dev/null'
"$M" tail h1 > "$T/tail.live" 2>&1 & TAILPID=$!
wait_for 5 '[ -s "$T/tail.live" ]'
"$M" send h1 "followed" >/dev/null
wait_for 15 'grep -q "followed" "$T/tail.live"'
check "tail follows new turns live" 'grep -q "→ .*followed" "$T/tail.live"'
kill $TAILPID 2>/dev/null; wait $TAILPID 2>/dev/null
H1T="$MINION_HOME/host/tasks/h1/transcript.jsonl"; pkill -f "$H1T"   # the follow that killing minion tail leaves behind

finish
