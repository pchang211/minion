# shellcheck shell=bash
# Shared by the headless runner (on the worker's host), `minion tail` and the web
# page. Turns an agent's raw JSON event stream into small, agent-neutral events:
#   {"k":"turn","n":3,"at":<epoch>,"prompt":"..."}   written by the runner
#   {"k":"take","at":..} / {"k":"back","at":..}       take-over and hand-back
#   {"k":"init","model":"..","sid":".."}
#   {"k":"text","t":"..."}                            the agent's reply
#   {"k":"tool","name":"Bash","arg":"..."}           a tool call or command
#   {"k":"done","secs":12,"cost":0.04} | {"k":"done","tin":..,"tout":..}
#   {"k":"err","t":"..."}
# and those events into one-line text for terminals.
# Plain shell and jq only: this file is copied to Coder hosts as is.

minion_events_jq() {  # <agent> -> jq program: raw line (-R) -> compact events
  local agent=$1
  printf '%s\n' 'def clip(n): tostring | gsub("\n"; " ") | .[0:n];'
  case "$agent" in
    claude) printf '%s\n' 'def ev: if .type == "assistant" then (.message.content[]? |
          if .type == "text" then {k: "text", t: .text}
          elif .type == "tool_use" then {k: "tool", name: .name, arg: ((.input.command // .input.file_path // .input.pattern // .input.description // (.input | tostring)) | clip(300))}
          else empty end)
        elif .type == "result" then {k: "done", secs: (((.duration_ms // 0) / 1000) | floor), cost: (((.total_cost_usd // 0) * 100 | round) / 100)}
        elif .type == "system" and .subtype == "init" then {k: "init", model: (.model // ""), sid: (.session_id // "")}
        elif .type == "minion" then del(.type)
        else empty end;' ;;
    codex) printf '%s\n' 'def ev: if .type == "item.completed" and .item.type == "agent_message" then {k: "text", t: .item.text}
        elif .type == "item.started" and .item.type == "command_execution" then {k: "tool", name: "shell", arg: (.item.command | clip(300))}
        elif .type == "item.completed" and .item.type == "file_change" then {k: "tool", name: "edit", arg: ((.item.changes // []) | map(.path) | join(", "))}
        elif .type == "thread.started" then {k: "init", model: "", sid: .thread_id}
        elif .type == "turn.completed" then {k: "done", tin: (.usage.input_tokens // 0), tout: (.usage.output_tokens // 0)}
        elif .type == "turn.failed" or .type == "error" then {k: "err", t: ((.error.message // .message // "error") | tostring)}
        elif .type == "minion" then del(.type)
        else empty end;' ;;
    *) printf '%s\n' 'def ev: if .type == "minion" then del(.type) else {k: "text", t: tojson} end;' ;;
  esac
  printf '%s\n' '. as $line | (fromjson? // null) as $e | if $e == null then (if $line == "" then empty else {k: "text", t: $line} end) else ($e | ev) end'
}

minion_text_jq() {  # jq program: compact event -> one line of text
  printf '%s\n' 'def hms: (. // 0) | strflocaltime("%H:%M:%S");
  if .k == "turn" then "\n── turn \(.n) · \(.at | hms)" + (if (.prompt // "") != "" then "\n→ " + (.prompt | gsub("\n+"; " ") | .[0:300]) else "" end)
  elif .k == "text" then "⏺ " + .t
  elif .k == "tool" then "  → \(.name): \(.arg)"
  elif .k == "done" then (if has("cost") then "── turn finished in \(.secs)s · $\(.cost) for the conversation so far" elif has("tin") then "── turn finished (\(.tin) in, \(.tout) out tokens)" else "── turn finished" end)
  elif .k == "init" then "── " + (if (.model // "") != "" then .model + " · " else "" end) + "session \(.sid)"
  elif .k == "err" then "!! " + .t
  elif .k == "take" then "\n── taken over at \(.at | hms). This is the worker'"'"'s own conversation. End the take-over by exiting the agent (/exit or Ctrl-D) or with minion release; detaching (Ctrl-b d) leaves it taken over. Messages wait until it ends."
  elif .k == "back" then "\n── handed back at \(.at | hms); new messages run as headless turns"
  else empty end'
}

# Filters for a pipe: raw agent output -> compact events / -> text.
minion_events() { command jq -McR --unbuffered "$(minion_events_jq "$1")"; }
minion_text() { command jq -Mr --unbuffered "$(minion_text_jq)"; }
