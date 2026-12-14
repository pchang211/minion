#!/usr/bin/env bash
# Headless worker runner. Runs ON the worker's host, inside its tmux session
# (minion-<id>), so attach/peek/web keep working and show a live transcript.
#
# Usage: host-runner.sh <task dir>      (settings come from <task dir>/runner.env)
#
# Runs one non-interactive agent turn at a time (`claude -p`, `codex exec`):
#   - the first turn gets the brief;
#   - each later turn starts when messages land in inbox/ and gets them as its
#     prompt (delivering them is the acknowledgement: they move to inbox/handled/);
#   - an `editing` file (`minion edit`) holds the worker: no turn starts while
#     it exists, and hl.turn says `editing`;
#   - a `takeover` file switches the pane to an interactive session on the same
#     conversation (`minion take`), with a hint on the session's status line;
#     when the user exits it, or `minion release` stops it (its pid is in
#     hl.takepid), headless resumes. Detaching leaves it running.
# Files it keeps in the task dir: transcript.jsonl (all raw agent events, plus
# minion's own turn / take-over events, which `minion tail` and the web page show), turn-N.jsonl,
# hl.turn (running|idle|interactive|editing), hl.pid (agent pid during a turn),
# hl.started, hl.sid (codex thread id), agent.err.
tdir=$1
# shellcheck disable=SC1091
. "$tdir/runner.env"   # HL_AGENT HL_SID HL_FIRST HL_NEXT HL_TAKE HL_FIRST_PROMPT
# shellcheck disable=SC1091
. "$tdir/render.sh"   # minion_events, minion_text
# shellcheck disable=SC1091
. "$tdir/usage.sh"    # usage_codex_log, usage_codex_context
st=$tdir/status inbox=$tdir/inbox
mkdir -p "$inbox/handled"
have_jq=0; command -v jq >/dev/null 2>&1 && have_jq=1

sid() { if [ -s "$tdir/hl.sid" ]; then cat "$tdir/hl.sid"; else printf '%s' "$HL_SID"; fi; }
note() { echo "$(date +%s) $1" >> "$st"; }
last_state() { tail -n 1 "$st" 2>/dev/null | sed -n 's/^[0-9]* \([a-z-]*\):.*/\1/p'; }
bold() { printf '\n\033[1m%s\033[0m\n' "$*"; }

# Human-readable view of the agent's JSON event stream (lib/render.sh).
render() {
  if [ "$have_jq" = 1 ]; then minion_events "$HL_AGENT" | minion_text; else cat; fi
}

# Record one of minion's own events in the transcript and show it in the pane.
event() {  # <k> [--arg name value ...] -> {"type":"minion","k":<k>,"at":<now>,<name>:<value>...}
  local k=$1; shift
  if [ "$have_jq" = 1 ]; then
    jq -cn --arg k "$k" --argjson at "$(date +%s)" "$@" '$ARGS.named + {type: "minion"}' \
      | tee -a "$tdir/transcript.jsonl" | render
  else
    bold "── $k · $(date '+%H:%M:%S')"
  fi
}

# The agent's final reply in one turn's output, for the "no report" note.
final_text() {  # <turn file>
  [ "$have_jq" = 1 ] || { tail -n 1 "$1"; return; }
  case "$HL_AGENT" in
    claude) jq -r 'select(.type == "result") | .result // empty' "$1" 2>/dev/null | tail -n 1 ;;
    codex) jq -r 'select(.type == "item.completed" and .item.type == "agent_message") | .item.text' "$1" 2>/dev/null | tail -n 1 ;;
    *) tail -n 1 "$1" ;;
  esac
}

run_turn() {  # <prompt> [system]
  local cmd n out rc rollout= offset=1 fresh=0
  if [ -s "$tdir/hl.started" ]; then cmd=${HL_NEXT//@SID@/$(sid)}; else cmd=$HL_FIRST; fresh=1; fi
  echo 1 > "$tdir/hl.started"; echo running > "$tdir/hl.turn"
  n=$(( $(cat "$tdir/hl.turns" 2>/dev/null || echo 0) + 1 ))
  echo "$n" > "$tdir/hl.turns.tmp.$$" && mv -f "$tdir/hl.turns.tmp.$$" "$tdir/hl.turns" || return 1
  out="$tdir/turn-$n.jsonl"
  if [ "${2:-}" = system ]; then
    mkdir -p "$tdir/usage" && touch "$tdir/usage/system-$n"
  fi
  if [ "$HL_AGENT" = codex ] && [ "$fresh" = 0 ] && [ -s "$tdir/hl.sid" ]; then
    rollout=$(usage_codex_log "$(sid)")
    if [ -n "$rollout" ]; then
      if offset=$(wc -c < "$rollout"); then offset=$((offset + 1)); else rollout=''; fi
    fi
  fi
  event turn --argjson n "$n" --arg prompt "$1"
  # exec makes $! the agent itself, so `minion take --now` can stop it.
  eval "exec $cmd \"\$1\"" < /dev/null 2>> "$tdir/agent.err" > >(tee -a "$tdir/transcript.jsonl" "$out" | render) &
  echo $! > "$tdir/hl.pid"
  wait $!; rc=$?
  rm -f "$tdir/hl.pid"; sleep 0.5
  if [ "$HL_AGENT" = codex ] && [ ! -s "$tdir/hl.sid" ] && [ "$have_jq" = 1 ]; then
    jq -r 'select(.type == "thread.started") | .thread_id' "$out" 2>/dev/null | head -n 1 > "$tdir/hl.sid"
  fi
  if [ "$HL_AGENT" = codex ] && [ "$have_jq" = 1 ]; then
    [ "$fresh" = 0 ] || rollout=$(usage_codex_log "$(sid)")
    if [ -n "$rollout" ] && mkdir -p "$tdir/usage"; then
      local sample="$tdir/usage/context-$n.json"
      usage_codex_context "$rollout" "$offset" "$n" > "$sample.tmp.$$" && mv -f "$sample.tmp.$$" "$sample"
    fi
  fi
  echo idle > "$tdir/hl.turn"
  # Stopped on purpose by `minion take --now` or `minion edit --now`.
  { [ -f "$tdir/takeover" ] || [ -f "$tdir/editing" ]; } && return 0
  if [ "$rc" != 0 ]; then
    note "failed: $HL_AGENT exited with code $rc: $(tail -n 3 "$tdir/agent.err" 2>/dev/null | tr '\n' ' ' | cut -c1-200)"
  else
    case "$(last_state)" in
      ''|working|starting) note "paused: turn ended without a status report. Last reply: $(final_text "$out" | tr '\n' ' ' | cut -c1-200)" ;;
    esac
  fi
}

# While a take-over lasts, the session's status line says how to end it: the
# agent's full-screen UI hides the pane's own text, and detaching does not end it.
take_hint() {  # on|off
  [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] || return 0
  if [ "$1" = on ]; then
    tmux set-option -q -t "$TMUX_PANE" status-right-length 200 \; \
      set-option -q -t "$TMUX_PANE" status-right " TAKEN OVER · end it: /exit or Ctrl-D (or minion release $(basename "$tdir")) · Ctrl-b d detaches, still taken over " 2>/dev/null
  else
    tmux set-option -q -u -t "$TMUX_PANE" status-right \; set-option -q -u -t "$TMUX_PANE" status-right-length 2>/dev/null
  fi
  return 0
}

take_over() {
  rm -f "$tdir/takeover"
  echo interactive > "$tdir/hl.turn"
  event take
  take_hint on
  # sh records its pid, then becomes the agent, so `minion release` can stop it.
  eval "sh -c 'echo \$\$ > \"\$0\"; exec \"\$@\"' $(printf '%q' "$tdir/hl.takepid") ${HL_TAKE//@SID@/$(sid)}"
  rm -f "$tdir/hl.takepid"
  # An agent stopped from outside can leave the terminal in its full-screen mode.
  stty sane 2>/dev/null; printf '\033[?1049l\033[?25h'
  take_hint off
  echo idle > "$tdir/hl.turn"
  event back
}

deliver() {  # run one turn with every waiting message
  local f files prompt count=0
  files=$(ls "$inbox"/*.msg 2>/dev/null | sort)
  [ -n "$files" ] || return 1
  prompt=''
  for f in $files; do
    count=$((count + 1))
    prompt="$prompt

--- message $(basename "$f" .msg) ---
$(cat "$f")"
    mv "$f" "$inbox/handled/"
  done
  run_turn "[minion message] $count new message(s) for you. Act on them, report as your brief says, then end your turn.$prompt"
}

if [ ! -s "$tdir/hl.started" ]; then
  run_turn "$HL_FIRST_PROMPT" system
elif [ "$(cat "$tdir/hl.turn" 2>/dev/null)" = running ]; then
  run_turn "minion restarted your session while your previous turn was in progress. Re-read $tdir/brief.md if you need to, then continue where you left off." system
else
  bold "── runner restarted · $(date '+%H:%M:%S') · waiting for messages"
fi
while :; do
  if [ -f "$tdir/takeover" ]; then take_over; continue; fi
  if [ -f "$tdir/editing" ]; then echo editing > "$tdir/hl.turn"; sleep 2; continue; fi
  [ "$(cat "$tdir/hl.turn" 2>/dev/null)" = editing ] && echo idle > "$tdir/hl.turn"
  deliver || sleep 2
done
