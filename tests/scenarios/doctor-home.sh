#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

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

# folder pre-trust, against a throwaway HOME
mkdir -p "$T/fakehome" "$T/trustme"
HOME="$T/fakehome" bash "$ROOT/lib/host-trust.sh" claude "$T/trustme"
HOME="$T/fakehome" bash "$ROOT/lib/host-trust.sh" codex "$T/trustme"
TP=$(cd "$T/trustme" && pwd -P)
check "claude folder trust recorded" 'jq -e --arg d "$TP" ".projects[\$d].hasTrustDialogAccepted == true" "$T/fakehome/.claude.json" >/dev/null'
check "codex folder trust recorded" 'grep -qF "[projects.\"$TP\"]" "$T/fakehome/.codex/config.toml"'

# projects can add worktrees from an existing checkout instead of minion's own clone
git clone -q "$T/origin.git" "$T/mycheckout"
"$M" project add mine "file://$T/origin.git" - - clone="$T/mycheckout" >/dev/null
"$M" spawn c1 --kind research --project mine --mode headless --agent "$H" --task "e" >/dev/null
check "clone= adds the worktree from the existing checkout" '[ "$(git -C "$MINION_HOME/host/worktrees/c1" rev-parse --path-format=absolute --git-common-dir)" = "$(cd "$T/mycheckout" && pwd -P)/.git" ] && [ ! -e "$MINION_HOME/host/projects/mine" ]'
check "the task records which checkout it came from" 'grep -q "^clone=$(cd "$T/mycheckout" && pwd -P)$" "$MINION_HOME/tasks/c1/meta"'
check "project remove refuses while an unfinished task uses it" '"$M" project remove mine 2>&1 | grep -q "tasks still on project mine: c1"'
# This scenario has no watcher, so wait for the runner's own completion signal.
if ! wait_for 15 'turn_finished c1 1'; then
  fail "the worker using an existing checkout completed its first turn"
fi
"$M" done c1 --discard >/dev/null
check "a project can be removed and re-added once its tasks are done" '"$M" project remove mine >/dev/null && "$M" project add mine "file://$T/origin.git" >/dev/null && "$M" projects | grep -q "^mine file://$T/origin.git - -$"'
check "cleanup removes the worktree from the existing checkout" '! git -C "$T/mycheckout" worktree list | grep -q worktrees/c1'
mkdir -p "$T/fh"
HOME="$T/fh" "$M" project add tilde "file://$T/origin.git" - - clone="$T/fh/nothere" >/dev/null
check "a clone path under your home is stored as ~/" 'grep -q "^tilde .* clone=~/nothere$" "$MINION_HOME/projects.conf"'
check "spawn refuses when the existing checkout is missing" 'HOME="$T/fh" "$M" spawn c2 --kind research --project tilde --mode headless --agent "$H" --task "f" 2>&1 | grep -q "no git checkout at $T/fh/nothere"'

fake_coder
fake_gh
export PATH="$T/ghbin:$PATH"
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
