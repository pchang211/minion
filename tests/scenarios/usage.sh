#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

# Pre-existing Claude streams can be summarized without restarting the runner.
mkdir -p "$T/claude/inbox/handled"
echo 3 > "$T/claude/hl.turns"
cat > "$T/claude/turn-1.jsonl" <<'JSON'
{"type":"assistant","message":{"content":[{"text":"private response text"}],"usage":{"input_tokens":200}}}
true
{"type":"result","usage":{"input_tokens":3,"output_tokens":8,"cache_read_input_tokens":40,"cache_creation_input_tokens":9},"modelUsage":{"opus":{"inputTokens":900}}}
JSON
cat > "$T/claude/turn-2.jsonl" <<'JSON'
not JSON
{"type":"result","usage":{"input_tokens":2,"output_tokens":3,"cache_read_input_tokens":0,"cache_creation_input_tokens":0},"modelUsage":{"opus":{"inputTokens":999}}}
JSON
echo '{"type":"result", "usage":' > "$T/claude/turn-3.jsonl"
touch "$T/claude/inbox/1-old.msg"
. "$ROOT/lib/usage.sh"
U=$(task_usage "$T/claude" claude headless)
check "Claude sums per-turn input including cache, ignores cumulative model totals and marks missing turns"   'jq -e ".turns == 3 and .token_turns == 2 and .input_tokens == 54 and .output_tokens == 11 and .cache_read_input_tokens == 40 and .cache_write_input_tokens == 9" <<< "$U" >/dev/null'
check "missing context and untagged inbox deliveries stay distinct from genuine zeroes"   'jq -e ".context_latest_tokens == null and .context_peak_tokens == null and .context_window_tokens == null and .inbox_deliveries == {steering:0,watcher:0,unknown:1}" <<< "$U" >/dev/null && [[ "$U" != *"private response text"* ]]'
check "interactive tasks still count inbox deliveries while token and turn metrics are unavailable"   'task_usage "$T/claude" claude interactive | jq -e ".inbox_deliveries.unknown == 1 and .turns == null and .input_tokens == null" >/dev/null'

fake_coder
export PATH="$T/cbin:$PATH" CODEX_HOME="$T/ws-ws1/.codex"
cat > "$T/cbin/codex" <<'FAKE'
#!/usr/bin/env bash
n=$(cat "$MINION_TASK_DIR/hl.turns")
sid=$(cat "$MINION_TASK_DIR/hl.sid" 2>/dev/null)
sid=${sid:-00000000-0000-4000-8000-00000000000$n}
log="$CODEX_HOME/sessions/rollout-$sid.jsonl"
mkdir -p "$CODEX_HOME/sessions"
if [ ! -f "$log" ]; then
  printf '{"type":"session_meta","payload":{"id":"%s"}}\n' "$sid" > "$log"
fi
if [ "$n" = 2 ]; then
  echo '{"type":"turn.failed"}'
  exit 1
fi
printf '{"type":"thread.started","thread_id":"%s"}\n' "$sid"
for context in "$((150 - n * 10))" "$((80 - n * 10))"; do
  printf '{"type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":200,"last_token_usage":{"total_tokens":%s},"total_token_usage":{"total_tokens":9000}}}}\n' "$context" >> "$log"
done
echo '{"type":"turn.completed","usage":{"input_tokens":120,"output_tokens":3,"cached_input_tokens":70}}'
FAKE
chmod +x "$T/cbin/codex"
"$M" host add far coder:ws1 >/dev/null
"$M" spawn meter --mode headless --agent codex --host far --kind research --project demo --task meter >/dev/null
D="$T/ws-ws1/.minion-host/tasks/meter"
finished() { [ "$(cat "$D/hl.turns" 2>/dev/null)" = "$1" ] && [ "$(cat "$D/hl.turn" 2>/dev/null)" = idle ]; }
meter() {
  # Expire a fresh read's host cache between turns.
  [ "${1:-}" = --cached ] || rm -f "$MINION_HOME/state/live.far"
  "$M" status --json --all "$@" | jq -c 'map(select(.id == "meter"))[0].usage'
}
check "the remote worker emits usage before going idle" 'wait_for 15 "finished 1"'
check "status reads only the remote task's reported usage and context and reuses the cached answer"   'U=$(meter) && [ "$U" = "$(meter --cached)" ] && jq -e ".turns == 1 and .token_turns == 1 and .input_tokens == 120 and .cache_read_input_tokens == 70 and .cache_write_input_tokens == null and .context_latest_tokens == 70 and .context_peak_tokens == 140 and .context_window_tokens == 200 and .system_turns_observed == 1" <<< "$U" >/dev/null'

"$M" send meter "private steering text" >/dev/null
check "a failed turn leaves token coverage partial without recounting the previous completed turn"   'wait_for 15 "finished 2" && meter | jq -e ".turns == 2 and .token_turns == 1 and .input_tokens == 120 and .inbox_deliveries.steering == 1 and .context_sample_turn == 1" >/dev/null'
# An old rollout sample (for example, from a take-over) must not become a
# headless context peak on the next invocation.
printf '%s\n' '{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":900},"model_context_window":1000}}}' >> "$CODEX_HOME/sessions/rollout-$(cat "$D/hl.sid").jsonl"
LIB worker_post meter "private watcher text" watcher >/dev/null
check "automatic messages are counted separately and previous rollout events are excluded"   'wait_for 15 "finished 3" && meter | jq -e ".turns == 3 and .token_turns == 2 and .input_tokens == 240 and .inbox_deliveries == {steering:1,watcher:1,unknown:0} and .context_latest_tokens == 50 and .context_peak_tokens == 140" >/dev/null'

"$M" done meter >/dev/null
check "a closed task keeps a local, text-free snapshot that is readable without contacting its host"   'U=$(meter --cached) && jq -e ".input_tokens == 240 and .turns == 3 and .inbox_deliveries.steering == 1" <<< "$U" >/dev/null && [[ "$U" != *private* ]] && [ -s "$MINION_HOME/tasks/meter/usage.json" ]'
"$M" reopen meter >/dev/null
"$M" send meter again >/dev/null
check "a reopen adds only the new turn and delivery"   'wait_for 15 "finished 4" && meter | jq -e ".turns == 4 and .token_turns == 3 and .input_tokens == 360 and .inbox_deliveries == {steering:2,watcher:1,unknown:0}" >/dev/null'
tmux kill-session -t =minion-meter
"$M" resume meter --fresh >/dev/null
check "a fresh retry retains prior usage and starts sampling the new thread"   'wait_for 15 "finished 5" && meter | jq -e ".turns == 5 and .token_turns == 4 and .input_tokens == 480 and .context_latest_tokens == 30 and .context_peak_tokens == 140 and .system_turns_observed == 2" >/dev/null'
finish
