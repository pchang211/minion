#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

"$M" up >/dev/null
"$M" spawn t1 --kind ship --project demo --task "Interactive worker" >/dev/null
spawn_headless h1 --task "Edit a worktree"

# minion edit: hold a headless worker, a shell in its worktree, the changes sent as steering
H1D="$MINION_HOME/host/tasks/h1"; H1W="$MINION_HOME/host/worktrees/h1"
wait_for 10 'turn_finished h1 1'
printf 'one\ntwo\n' > "$H1W/notes.txt"; git -C "$H1W" add notes.txt; git -C "$H1W" commit -q -m "worker's notes"
tmux wait-for -L smoke-edit
cat > "$T/editshell" <<EOF
#!/bin/sh
# A fake login shell: edits one file, adds one, then waits for the test to let it exit.
printf '%s %s %s\n' "\$PWD" "\$MINION_EDIT" "\$1" > "$T/edit.shell"
printf 'one\nTWO\n' > notes.txt; echo "brand new" > new.txt
env -u TMUX tmux wait-for -L smoke-edit
env -u TMUX tmux wait-for -U smoke-edit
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
# An editing runner writes hl.turn once per pass. Observe another pass after
# queuing the message, and check that the runner has not started a second turn.
"$M" send h1 "during edit" >/dev/null
turn_mtime() { python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$H1D/hl.turn"; }
edited_at=$(turn_mtime)
wait_for 8 '[ "$(turn_mtime)" != "$edited_at" ]'
check "messages wait while the worker is held" '[ "$(turn_mtime)" != "$edited_at" ] && [ -n "$(ls "$H1D/inbox/"*.msg 2>/dev/null)" ] && [ "$(cat "$H1D/hl.turn")" = editing ] && [ "$(cat "$H1D/hl.turns")" = 1 ]'
tmux wait-for -U smoke-edit
wait_for 15 'tmux capture-pane -p -t edit1 | grep -q "Note for h1 (optional, Enter to skip):"'
check "edit says it is checking, then sending, the changes as soon as the shell closes" 'tmux capture-pane -p -t edit1 | grep -A1 "^Checking h1.s worktree for changes…$" | grep -q "^Sending edit changes to h1…$"'
check "edit shows the stat before asking for a note" 'tmux capture-pane -p -t edit1 | grep -q "2 files changed, 2 insertions(+), 1 deletion(-)"'
tmux send-keys -t edit1 "keep the new file" Enter
wait_for 15 'tmux capture-pane -p -t edit1 | grep -q "EDIT-EXIT=0"'
tmux capture-pane -p -J -S -300 -t edit1 > "$T/edit.screen"
check "edit shows the message it sends, framed, with the note and the diff, then that it was sent" 'grep -q "^── Message to h1 ──" "$T/edit.screen" && grep -q "^── End of message ──" "$T/edit.screen" && sed -n "/^── Message to h1/,/^── End of message/p" "$T/edit.screen" > "$T/edit.shown" && grep -q "^Note from the user: keep the new file$" "$T/edit.shown" && grep -q "^+TWO$" "$T/edit.shown" && grep -q "^Diff (base tree" "$T/edit.shown" && [ "$(sed -n "/^── End of message/,\$p" "$T/edit.screen" | grep -c "^Sent to h1; it gets this as its next turn.$")" = 1 ]'
wait_for 15 'turn_finished h1 2'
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
wait_for 15 'turn_finished h1 3'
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

finish
