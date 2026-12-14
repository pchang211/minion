# shellcheck shell=bash
# Worker-side usage collection. Only these numeric projections leave the host.

usage_codex_log() {  # <thread id>
  case "$1" in ''|*[!a-fA-F0-9-]*) return ;; esac
  find "${CODEX_HOME:-$HOME/.codex}/sessions" -name "*-$1.jsonl" -print 2>/dev/null | head -n 1
}

usage_codex_context() {  # <rollout file> <start byte (1-based)> <turn>
  tail -c +"$2" "$1" | jq -Rcn --argjson turn "$3" '
    def count: if type == "number" and . >= 0 then . else null end;
    reduce (inputs | fromjson? | objects | select(.type == "event_msg")
            | .payload | objects | select(.type == "token_count") | .info | objects
            | {latest: (.last_token_usage.total_tokens | count), window: (.model_context_window | count)}
            | select(.latest != null)) as $sample
      (null; $sample + {peak: ([.peak, $sample.latest] | max)})
    | select(. != null) | {context: (. + {turn: $turn})}'
}

usage_turn_tokens() {  # <agent> <turn file>
  jq -Rcn --arg agent "$1" '
    def count: if type == "number" and . >= 0 then . else null end;
    def codex:
      {input: (.usage.input_tokens | count), output: (.usage.output_tokens | count),
       cache_read: (.usage.cached_input_tokens | count), cache_write: (.usage.cache_write_input_tokens | count)};
    def claude:
      ((.usage | objects // {}) | {input: (.input_tokens | count), output: (.output_tokens | count),
                 cache_read: (.cache_read_input_tokens | count), cache_write: (.cache_creation_input_tokens | count)})
      | .input = (if [.input, .cache_read, .cache_write] | all(. != null) then
                    .input + .cache_read + .cache_write
                  else null end);
    reduce (inputs | fromjson? | objects |
            if $agent == "codex" and .type == "turn.completed" then codex
            elif $agent == "claude" and .type == "result" then claude
            else empty end) as $terminal (null; $terminal)' < "$2"
}

task_usage() {  # <task dir> <agent> <mode> [closed]
  local t=$1 agent=$2 mode=$3 closed=${4:-} turns=null running='' f cache n tokens
  local files=()
  [ -d "$t" ] && command -v jq >/dev/null 2>&1 || { echo null; return; }
  if [ "$mode" = headless ]; then
    turns=$(cat "$t/hl.turns" 2>/dev/null)
    case "$turns" in ''|*[!0-9]*) turns=null ;; esac
    if [ "$closed" != closed ] && [ "$(cat "$t/hl.turn" 2>/dev/null)" = running ]; then running=$turns; fi
  fi
  {
    if [ "$mode" = headless ]; then
      for f in "$t"/turn-*.jsonl; do
        [ -f "$f" ] || continue
        n=${f##*/turn-}; n=${n%.jsonl}
        case "$n" in ''|*[!0-9]*) continue ;; esac
        [ "$n" = "$running" ] && continue
        case "$agent" in claude|codex) ;; *) break ;; esac
        cache="$t/usage/tokens-$n.json"
        if [ -s "$cache" ]; then
          files+=("$cache")
        else
          tokens=$(usage_turn_tokens "$agent" "$f") || continue
          # Cache only terminal reports. A runner still flushing output may
          # finish writing a result after a status read.
          if [ "$tokens" != null ]; then
            printf '%s\n' "$tokens"
            if mkdir -p "$t/usage"; then
              printf '%s\n' "$tokens" > "$cache.tmp.$$" && mv -f "$cache.tmp.$$" "$cache"
            fi
          fi
        fi
      done
      for f in "$t"/usage/context-*.json; do
        [ ! -s "$f" ] || files+=("$f")
      done
      [ "${#files[@]}" = 0 ] || cat "${files[@]}"

      for f in "$t"/usage/system-*; do
        [ -f "$f" ] && echo '{"system":true}'
      done
    fi
    # Names carry provenance without changing inbox text. A file may move
    # between the two glob expansions; deduplicate by its name.
    if [ -d "$t/inbox" ]; then
      (
        shopt -s nullglob
        for f in "$t"/inbox/*.msg; do printf '%s\n' "${f##*/}"; done
        for f in "$t"/inbox/handled/*.msg; do printf '%s\n' "${f##*/}"; done
      ) | sort -u | awk '
        /-steering\.msg$/ {steering++; next}
        /-watcher\.msg$/ {watcher++; next}
        {unknown++}
        END {printf "{\"messages\":{\"steering\":%d,\"watcher\":%d,\"unknown\":%d}}\n", steering, watcher, unknown}'
    fi
  } | jq -cs --argjson turns "$turns" --argjson at "$(date +%s)" '
    def sum_reported($key): map(.[$key] | select(. != null)) | add;
    (map(select(.context != null) | .context)) as $contexts
    | ($contexts | max_by(.turn)) as $latest
    | {token_scope: "headless", observed_at: $at, turns: $turns,
       token_turns: (if $turns == null then null else map(select(.input != null and .output != null)) | length end),
       input_tokens: sum_reported("input"), output_tokens: sum_reported("output"),
       cache_read_input_tokens: sum_reported("cache_read"), cache_write_input_tokens: sum_reported("cache_write"),
       context_latest_tokens: $latest.latest, context_peak_tokens: ($contexts | map(.peak) | max),
       context_window_tokens: $latest.window, context_sample_turn: $latest.turn,
       inbox_deliveries: (map(.messages | select(. != null)) | first),
       system_turns_observed: (map(select(.system)) | if length > 0 then length else null end)}'
}
