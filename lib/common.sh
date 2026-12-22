# shellcheck shell=bash
# Shared paths, config, logging and key=value record helpers.
# Written for bash 3.2+ (macOS /bin/bash) as well as Linux bash 5.

MINION_HOME=${MINION_HOME:-$HOME/.minion}
TASKS_DIR="$MINION_HOME/tasks"
SUP_DIR="$MINION_HOME/supervisor"
STATE_DIR="$MINION_HOME/state"
LOCAL_HOST_ROOT="$MINION_HOME/host"
SUP_SESSION=minion-supervisor
WATCH_SESSION=minion-watch
SLACK_SESSION=minion-slack

# Exact tmux targets. A bare `-t name` matches by prefix when no session is named
# exactly that, so `-t minion-t1` would hit minion-t1-x. `=name` matches only that
# session; `=name:` is its active pane (send-keys, capture-pane). Scripts sent to
# hosts can't call these: pass them the target built here.
tmux_session() { printf '=%s\n' "$1"; }  # <session> -> target for has-session, kill-session, attach, list-clients
tmux_pane() { printf '=%s:\n' "$1"; }    # <session> -> target for send-keys, capture-pane

# Task states in which a worker still occupies a slot.
LIVE_STATES_RE='^(starting|working|paused|needs-decision|blocked|pr|ready)$'

# Defaults; $MINION_HOME/config overrides them.
SUPERVISOR_AGENT=claude
SUPERVISOR_MODEL=            # empty = the agent's own default
WORKER_AGENT=claude
WORKER_MODEL=
MAX_WORKERS=5
MAX_PRS=5                    # PRs one ship task may split into
TRUST_MINION_FOLDERS=1
WORKER_MODE=headless         # headless: one-shot turns (claude -p / codex exec); interactive: a live TUI
REVIEW_SKILL=                # skill review tasks follow (empty or none = the built-in review)
PR_SKILL=                    # PR-writing skill for ship tasks (empty or none = built-in)
REPORT_SKILL=                # report-writing skill for research tasks (empty or none = built-in)
AGENT_VIM=0                  # 1 keeps your vim keybindings in minion's agent sessions
CLAUDE_FLAGS="--permission-mode auto"   # model-reviewed approvals; "--dangerously-skip-permissions" for full bypass
CODEX_FLAGS="--dangerously-bypass-approvals-and-sandbox"
POLL_SECS=15
BABYSIT_SECS=120
RERING_SECS=120
RERING_MAX=3
SUP_QUIET_SECS=15            # hold the supervisor's doorbell until you have not typed there for this long
STALE_SECS=1200
AUTO_RESUME_MAX=2            # watcher restarts of a worker whose session ended
PRUNE_DAYS=14                # minion prune deletes records of tasks cleaned up this many days ago
SLACK_ENABLED=0
SLACK_DM_KINDS=review          # task kinds that also message you in your Slack DM (review only for now); empty = off
WEB_ENABLED=1
WEB_PORT=8787
WEB_BASE_URL=
WEB_SESSION=minion-web

minion_load_config() {
  # shellcheck disable=SC1091
  [ -f "$MINION_HOME/config" ] && . "$MINION_HOME/config"
  # shellcheck disable=SC1091
  [ -f "$MINION_HOME/secrets" ] && . "$MINION_HOME/secrets"
  return 0
}

die() { printf 'minion: %s\n' "$*" >&2; exit 1; }
warn() { printf 'minion: %s\n' "$*" >&2; }
log() { mkdir -p "$STATE_DIR"; printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "$*" >> "$STATE_DIR/minion.log"; }
now() { date +%s; }

# Opt-in timings (MINION_TUI_TIMING=1, to profile minion tui): one line per
# measured step in state/tui-timing.log, or in the file MINION_TUI_TIMING names
# when it is an absolute path. Mark a start with t0=${EPOCHREALTIME:-$SECONDS}
# (no fork; bash 3.2 has no EPOCHREALTIME, so whole seconds there).
timing_log() {  # <start mark> <what...>
  case "${MINION_TUI_TIMING:-0}" in 0|'') return 0 ;; esac
  local f=$MINION_TUI_TIMING start=$1 ms; shift
  case "$start" in
    *[!0-9]*) ms=$(( (${EPOCHREALTIME//[!0-9]/} - ${start//[!0-9]/}) / 1000 )) ;;
    *) ms=$(( (SECONDS - start) * 1000 )) ;;
  esac
  case "$f" in /*) ;; *) mkdir -p "$STATE_DIR"; f="$STATE_DIR/tui-timing.log" ;; esac
  printf '%s bash[%s] %6dms %s\n' "$(date '+%H:%M:%S')" "$$" "$ms" "$*" >> "$f"
}

need() { command -v "$1" >/dev/null 2>&1 || die "missing dependency: $1"; }

valid_id() { case "$1" in ''|*[!a-z0-9-]*|-*) return 1 ;; *) return 0 ;; esac; }

# ---- key=value records (task meta). Values are single-line. ----
meta_file() { printf '%s/%s/meta' "$TASKS_DIR" "$1"; }

meta_get() {  # <id> <key>
  local f; f=$(meta_file "$1")
  [ -f "$f" ] || return 1
  # Last assignment wins.
  sed -n "s/^$2=//p" "$f" | tail -n 1
}

meta_set() {  # <id> <key> <value>
  local f tmp; f=$(meta_file "$1")
  case "$3" in *$'\n'*) die "meta value for $2 must be one line" ;; esac
  tmp="$f.tmp.$$"
  { [ -f "$f" ] && grep -v "^$2=" "$f"; printf '%s=%s\n' "$2" "$3"; } > "$tmp"
  mv "$tmp" "$f"
}

task_exists() { [ -f "$(meta_file "$1")" ]; }
task_ids() { [ -d "$TASKS_DIR" ] || return 0; for d in "$TASKS_DIR"/*/; do [ -f "$d/meta" ] && basename "$d"; done; }

# ---- config tables (projects.conf, hosts.conf): whitespace separated, # comments ----
conf_lookup() {  # <file> <name> -> prints the rest of the line
  [ -f "$1" ] || return 1
  awk -v n="$2" '$1==n && $0 !~ /^#/ { $1=""; sub(/^ +/, ""); print; found=1; exit } END { exit !found }' "$1"
}

shq() { printf '%q' "$1"; }
# Quote one word for a remote command line (coder ssh): single quotes, passed
# literally by any POSIX shell or zsh. shq is not enough there: it leaves a leading
# = bare, and zsh (a common login shell) expands =word to a command's path.
rq() { local q="'\\''"; printf "'%s'" "${1//\'/$q}"; }
