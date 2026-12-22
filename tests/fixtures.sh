# shellcheck shell=bash

# origin repo
git init -q -b main "$T/seed"
git -C "$T/seed" commit -q --allow-empty -m init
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
WEB_ENABLED=0
EOF
"$M" project add demo "file://$T/origin.git" >/dev/null
"$M" project add demo2 "file://$T/origin.git" - - model=m-proj >/dev/null

H="script:$ROOT/tests/fake-headless.sh"
HS() { sed -n "s/^state=//p" "$MINION_HOME/tasks/$1/meta"; }
idle() { [ "$(HS "$1")" = "$2" ] && [ "$(cat "$MINION_HOME/host/tasks/$1/hl.turn" 2>/dev/null)" = idle ]; }

# Wait for the requested fake agent invocation and for the real runner to be idle.
turn_finished() {  # <id> <turn number>
  local dir="$MINION_HOME/host/tasks/$1"
  [ -e "$dir/fake-finished-$2" ] && [ "$(cat "$dir/hl.turn" 2>/dev/null)" = idle ]
}

LIB() {  # run minion's own functions, with the stand-in gh and PR checks due now
  PATH="$T/ghbin:$PATH" MINION_HOME="$MINION_HOME" MINION_ROOT="$ROOT" bash -c '
    for f in common host agent inbox prs task review-approval watch prune slack; do . "$MINION_ROOT/lib/$f.sh"; done
    minion_load_config; BABYSIT_SECS=0; "$@"' _ "$@"
}

# A stand-in gh serves the numbered or default PR fixture and records merges.
fake_gh() {
  mkdir -p "$T/ghbin"
  cat > "$T/ghbin/gh" <<EOF
#!/bin/bash
case "\$1 \$2" in
  "auth status") exit 0 ;;
  "pr merge") echo "\$3" >> "$T/merged"; exit 0 ;;
  "pr view") ;;
  *) exit 1 ;;
esac
n=\$(printf '%s' "\$*" | grep -oE 'pull/[0-9]+' | head -n 1 | cut -d/ -f2)
f="$T/pr-\$n.json"; [ -f "\$f" ] || f="$T/pr.json"
q=''; while [ \$# -gt 0 ]; do [ "\$1" = -q ] && q=\$2; shift; done
if [ -n "\$q" ]; then jq -r "\$q" "\$f"; else cat "\$f"; fi
EOF
  chmod +x "$T/ghbin/gh"
}

PRF() {  # <number> <state> <head branch> <base branch>; uses the fake PR worktree
  jq -n --arg s "$2" --arg hb "$3" --arg bb "$4" --arg h "$(git -C "$T/mswt" rev-parse -q --verify "$3" 2>/dev/null || echo 0000000000000000000000000000000000000000)" \
    '{state: $s, isDraft: false, mergeable: "MERGEABLE", reviewDecision: "", headRefOid: $h, headRefName: $hb, baseRefName: $bb, statusCheckRollup: [{name: "test", status: "IN_PROGRESS", conclusion: ""}], comments: [], reviews: []}' > "$T/pr-$1.json"
}

# Run the commands a Coder workspace would receive, in an isolated home.
fake_coder() {
  mkdir -p "$T/cbin"
  cat > "$T/cbin/coder" <<EOF
#!/bin/sh
[ "\$1" = ssh ] || exit 1
ws=\$2; shift 3
[ "\$ws" = down ] && { echo "workspace is stopped" >&2; exit 1; }
mkdir -p "$T/ws-\$ws"; HOME="$T/ws-\$ws" exec sh -c "\$*"
EOF
  chmod +x "$T/cbin/coder"
}

spawn_headless() {
  local id=$1
  shift
  "$M" spawn "$id" --kind ship --project demo --mode headless --agent "$H" "$@" >/dev/null &&
    wait_for 15 'idle "$id" needs-decision'
}

enable_web() {
  PORT=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])') || exit 1
  W="http://127.0.0.1:$PORT"
  printf 'WEB_ENABLED=1\nWEB_PORT=%s\n' "$PORT" >> "$MINION_HOME/config"
}

web_sign_in() {
  local url
  url=$("$M" web --url)
  wait_for 10 'curl -fsS -c "$T/jar" -o /dev/null "$url" 2>/dev/null'
}
