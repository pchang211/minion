#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

"$M" host add ws1 coder:ws1 >/dev/null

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

finish
