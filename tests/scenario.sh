# shellcheck shell=bash
# Sourced by a scenario. All commands inherit disposable homes and a private tmux server.
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
M="$ROOT/bin/minion"
T=$(mktemp -d /tmp/minion-test.XXXXXX) || exit 1
export HOME="$T/user" MINION_HOME="$T/home" TMUX_TMPDIR="$T/tmux"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME="Minion Tests" GIT_AUTHOR_EMAIL="tests@example.invalid"
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
export SHELL=/bin/bash
unset TMUX GH_TOKEN GITHUB_TOKEN CODER_WORKSPACE_NAME
mkdir -p "$HOME" "$TMUX_TMPDIR"
printf 'set -g default-shell /bin/bash\n' > "$HOME/.tmux.conf"
fails=0
. "$ROOT/tests/timing.sh"
start_timing
mkdir -p "$T/smoke"; : > "$T/smoke/times"; echo "start" > "$T/smoke/last"
note() {  # <ok|FAIL> <name>: print the result (and its time), and tell the watchdog we moved on
  printf '%s\n' "$2" > "$T/smoke/last"
  if [ -n "${SMOKE_TIMING:-}" ]; then
    local t; t=$(now_ms)
    printf '%-4s %6dms %s\n' "$1" $((t - last_ms)) "$2"
    printf '%d %s\n' $((t - last_ms)) "$2" >> "$T/smoke/times"
    last_ms=$t
  else
    printf '%-4s %s\n' "$1" "$2"; echo "- $2" >> "$T/smoke/times"
  fi
}
pass() { note ok "$1"; }
fail() { fails=$((fails + 1)); note FAIL "$1"; }
finish() {  # the summary; exits 0 when every check passed
  [ -f "$T/smoke/hung" ] && fails=$((fails + $(wc -l < "$T/smoke/hung")))
  if [ -n "${SMOKE_TIMING:-}" ]; then
    echo; echo "slowest steps (ms, each ending at the named check):"; sort -rn "$T/smoke/times" | head -n 15
    show_timing "scenario total"
  fi
  if [ "$fails" = 0 ]; then echo "all passed"; exit 0; fi
  echo "$fails failed"
  for log in "$MINION_HOME/sup-received.log" "$MINION_HOME/state/"{minion.log,watch.err}; do
    [ -f "$log" ] || continue
    printf '\n--- %s\n' "${log##*/}"
    cat "$log"
  done
  exit 1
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
[ -z "${SMOKE_RUNNER:-}" ] && command -v caffeinate >/dev/null 2>&1 && { caffeinate -i -w $$ & AWAKE=$!; }
echo "$WATCHDOG $AWAKE" > "$T/smoke/watchdog.pid"
cleanup() {
  kill "$WATCHDOG" $AWAKE 2>/dev/null; wait "$WATCHDOG" $AWAKE 2>/dev/null   # (wait: no job notices from bash 3.2)
  tmux kill-server 2>/dev/null
  if [ -d "$T/remote-tmux" ]; then TMUX_TMPDIR="$T/remote-tmux" tmux kill-server 2>/dev/null; fi
  if [ -d "$T/mv/tmux" ]; then TMUX_TMPDIR="$T/mv/tmux" tmux kill-server 2>/dev/null; fi
  if [ -n "${KEEP:-}" ]; then echo "kept $T"; else rm -rf "$T"; fi
}
trap cleanup EXIT

trap 'exit 130' INT
trap 'exit 143' TERM

. "$ROOT/tests/fixtures.sh"
