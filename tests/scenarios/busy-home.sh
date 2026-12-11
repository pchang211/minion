#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

# Coder's shell and tmux socket are separate from the supervisor's machine.
mkdir -p "$T/cbin" "$T/remote-tmux" "$T/remote-home"
remote_shell=$(command -v zsh || command -v bash)
cat > "$T/cbin/coder" <<EOF_CODER
#!/bin/bash
[ "\$1 \$2 \$3" = "ssh test-workspace --" ] || exit 1
shift 3
unset TMUX
export HOME="$T/remote-home" TMUX_TMPDIR="$T/remote-tmux"
exec "$remote_shell" -c "\$*"
EOF_CODER
chmod +x "$T/cbin/coder"
export PATH="$T/cbin:$PATH"
echo 'MAX_WORKERS=4' >> "$MINION_HOME/config"
"$M" host add far coder:test-workspace >/dev/null
"$M" up >/dev/null

remote_tmux() { TMUX_TMPDIR="$T/remote-tmux" tmux "$@"; }
saw_report() { grep -Fq "[$1] $2" "$MINION_HOME/sup-received.log" 2>/dev/null; }
task_status() { cat "$MINION_HOME/tasks/$1/status" 2>/dev/null; }

"$M" spawn px-long --kind ship --project demo --task "Long local worker" >/dev/null
"$M" spawn px --kind ship --project demo --task "Short local worker" >/dev/null
"$M" spawn remote1 --kind ship --project demo --host far --task "Remote worker" >/dev/null
wait_for 20 'saw_report px-long needs-decision && saw_report px needs-decision && saw_report remote1 needs-decision'
check "one watcher forwards reports from two local workers and a remote worker" \
  'saw_report px-long needs-decision && saw_report px needs-decision && saw_report remote1 needs-decision'
check "local and remote workers occupy different tmux servers" \
  'tmux has-session -t =minion-px && tmux has-session -t =minion-px-long && remote_tmux has-session -t =minion-remote1 && ! tmux has-session -t =minion-remote1 2>/dev/null && ! remote_tmux has-session -t =minion-px 2>/dev/null'

tmux send-keys -t =minion-px-long: -l LONG-ONLY-MARK
"$M" send px short-local >/dev/null
"$M" send remote1 remote-answer >/dev/null
wait_for 20 'saw_report px "done: answer was short-local" && saw_report remote1 "done: answer was remote-answer"'
check "local and remote answers reach only their own workers" \
  'saw_report px "done: answer was short-local" && saw_report remote1 "done: answer was remote-answer" &&
   task_status px | grep -qF "done: answer was short-local" &&
   task_status remote1 | grep -qF "done: answer was remote-answer" &&
   ! task_status px-long | grep -q "answer was"'

"$M" done px --discard >/dev/null
check "closing the short local id leaves the longer id and the remote worker running" \
  '! tmux has-session -t =minion-px 2>/dev/null && tmux has-session -t =minion-px-long &&
   remote_tmux has-session -t =minion-remote1 && "$M" peek px-long 20 | grep -q LONG-ONLY-MARK &&
   ! "$M" peek px 20 2>/dev/null | grep -q LONG-ONLY-MARK'

# Reproduce a poll that selected the task before it was closed and now reaches
# its host after the runtime directory has disappeared.
rm -rf "$MINION_HOME/host/tasks/px"
check "a poll already in flight skips a removed task without logging an error" \
  'LIB watch_task px 2>"$T/poll.err" && [ ! -s "$T/poll.err" ] &&
   grep -qx state=closed "$MINION_HOME/tasks/px/meta"'

# An ended remote worker must be noticed and restarted on that same remote server.
"$M" spawn remote2 --kind ship --project demo --host far --task "Restart me remotely" >/dev/null
wait_for 15 'saw_report remote2 needs-decision'
remote_tmux kill-session -t =minion-remote2
wait_for 20 'saw_report remote2 "watcher:" && task_status remote2 | grep -q "working: resumed"'
check "remote watcher polling restarts an ended session on its original host" \
  'grep -F "[remote2] watcher:" "$MINION_HOME/sup-received.log" | grep -q "restarted it" &&
   task_status remote2 | grep -q "working: resumed" && remote_tmux has-session -t =minion-remote2 &&
   ! tmux has-session -t =minion-remote2 2>/dev/null'

finish
