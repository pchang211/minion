# shellcheck shell=bash
# Optional Slack output, plain curl. Inbound events come from slack/bridge.py.
# Enabled by SLACK_ENABLED=1 in config and SLACK_BOT_TOKEN in secrets.

slack_require() {
  [ "$SLACK_ENABLED" = 1 ] || die "Slack is not enabled (set SLACK_ENABLED=1 in $MINION_HOME/config)"
  [ -n "${SLACK_BOT_TOKEN:-}" ] || die "SLACK_BOT_TOKEN missing from $MINION_HOME/secrets"
  need curl; need jq
}

slack_api() {  # <method> <json> -> response json; fails when ok != true
  local resp
  resp=$(curl -sS -X POST "https://slack.com/api/$1" \
    -H "Authorization: Bearer $SLACK_BOT_TOKEN" \
    -H 'Content-type: application/json; charset=utf-8' \
    --data "$2") || return 1
  if [ "$(printf '%s' "$resp" | jq -r .ok)" != true ]; then
    warn "slack $1: $(printf '%s' "$resp" | jq -r '.error // .')"; return 1
  fi
  printf '%s' "$resp"
}

slack_post() {  # <channel> <thread_ts|-|''> <text> [blocks-json] -> prints ts
  local thread=$2 body
  [ "$thread" = - ] && thread=''
  body=$(jq -n --arg c "$1" --arg t "$thread" --arg x "$3" --argjson b "${4:-null}" \
    '{channel:$c, text:$x, unfurl_links:false} + (if $t != "" then {thread_ts:$t} else {} end) + (if $b != null then {blocks:$b} else {} end)')
  slack_api chat.postMessage "$body" | jq -r .ts
}

slack_bridge_loop() {  # the Slack session's command: run the bridge, restart it when it exits non-zero
  local log; log=$(shq "$STATE_DIR/slack.log")
  printf '%s' "until ${SLACK_PYTHON:-python3} $(shq "$MINION_ROOT/slack/bridge.py"); do rc=\$?; echo \"\$(date +%Y-%m-%dT%H:%M:%S) bridge exited (\$rc); restarting in ${SLACK_RESTART_SECS:-30}s\" | tee -a $log; sleep ${SLACK_RESTART_SECS:-30}; done; exec bash -l"
}

slack_dm_channel() {
  [ -s "$STATE_DIR/slack.dm" ] || die "owner DM unknown; start the bridge once (minion up) so it can open the DM"
  cat "$STATE_DIR/slack.dm"
}

cmd_slack() {
  local sub=${1:-}; shift || true
  slack_require
  case "$sub" in
    reply)  # <channel>:<thread_ts> <text>
      local ref=${1:-}; shift || true
      [ -n "$ref" ] && [ $# -gt 0 ] || die "usage: minion slack reply <channel>:<thread_ts> <text>"
      slack_post "${ref%%:*}" "${ref#*:}" "$*" >/dev/null && echo "posted"
      ;;
    post)  # <channel|dm> <text>
      local ch=${1:-}; shift || true
      [ "$ch" = dm ] && ch=$(slack_dm_channel)
      slack_post "$ch" - "$*"
      ;;
    thread)  # <id> [<channel>:<thread_ts>]  bind a worker to a Slack thread
      local id=${1:-} ref=${2:-} ch ts attach steer
      task_exists "$id" || die "usage: minion slack thread <id> [<channel>:<thread_ts>]"
      attach=$(host_attach_cmd "$(meta_get "$id" host)" "minion-$id")
      if [ -n "$ref" ]; then
        ch=${ref%%:*}; ts=${ref#*:}
        case "$ch" in
          D*) steer="replies here go to the worker (start with \`sup \` to reach the supervisor)" ;;
          *) steer="to steer the worker, reply here and @mention me (put \`sup \` after the mention to reach the supervisor); replies without the mention are ignored" ;;
        esac
        if [ "$(meta_get "$id" kind)" = review ] && [ "${ch#D}" = "$ch" ]; then
          # A shared channel: coworkers read this thread, so a review stays quiet here
          # (the watcher mirrors nothing) and says only what they need to know.
          slack_post "$ch" "$ts" "Started reviewing $(meta_get "$id" review_pr). A short result will follow in this thread." >/dev/null || die "post failed"
        else
          slack_post "$ch" "$ts" "Started *$id* ($(meta_get "$id" kind), $(meta_get "$id" project)). Progress lands in this thread; $steer. Watch: \`$attach\`" >/dev/null || die "post failed"
        fi
      else
        ch=$(slack_dm_channel)
        ts=$(slack_post "$ch" - "*$id* ($(meta_get "$id" kind), $(meta_get "$id" project)) · replies in this thread go to the worker · watch: \`$attach\`") || die "post failed"
      fi
      meta_set "$id" slack_channel "$ch"; meta_set "$id" slack_ts "$ts"
      echo "bound $id to $ch:$ts"
      ;;
    ask-merge)  # <id> [--pr <n>]
      local id=${1:-} pr ch ts blocks n
      task_exists "$id" || die "usage: minion slack ask-merge <id> [--pr <n>]"
      if [ "${2:-}" = --pr ]; then n=${3:-}
      else set -- $(prs_open "$id"); [ $# = 1 ] || die "$id has $# open PRs; say which: minion slack ask-merge $id --pr <n>"; n=$1
      fi
      pr=$(pr_url "$id" "$n"); [ -n "$pr" ] || die "$id has no PR $n"
      ch=$(meta_get "$id" slack_channel); ts=$(meta_get "$id" slack_ts)
      [ -n "$ch" ] || { ch=$(slack_dm_channel); ts=''; }
      blocks=$(jq -n --arg pr "$pr" --arg id "$id" --arg n "$n" --arg label "$(pr_label "$id" "$n")" '[
        {type:"section", text:{type:"mrkdwn", text:("*\($id)* \($label) is green and approved: \($pr)\nMerge it?")}},
        {type:"actions", elements:[
          {type:"button", style:"primary", text:{type:"plain_text", text:"Merge"}, action_id:"minion_merge", value:($id + ":" + $n)},
          {type:"button", text:{type:"plain_text", text:"Hold"}, action_id:"minion_hold", value:($id + ":" + $n)}]}]')
      slack_post "$ch" "${ts:--}" "$id is ready to merge: $pr" "$blocks" >/dev/null && echo "asked"
      ;;
    *) die "usage: minion slack reply|post|thread|ask-merge ..." ;;
  esac
}

# The bridge's connection, from the state/slack.health file its watchdog writes every
# check (slack/bridge.py): state=starting|connected|disconnected|down, checked=, last_connected=,
# last_disconnect= (epoch seconds). Prints one "ok|warn|fail<TAB>text" line.
SLACK_HEALTH_STALE=${SLACK_HEALTH_STALE:-120}   # seconds without a check before "connected" is doubted
slack_bridge_health() {
  local f="$STATE_DIR/slack.health" state checked lc ld t
  if ! tmux has-session -t "$(tmux_session "$SLACK_SESSION")" 2>/dev/null; then
    printf 'warn\tthe Slack bridge is not running (minion up starts it)\n'; return
  fi
  [ -s "$f" ] || { printf 'warn\tthe Slack bridge has not reported its connection yet (see state/slack.log)\n'; return; }
  state=$(sed -n 's/^state=//p' "$f"); checked=$(sed -n 's/^checked=//p' "$f")
  lc=$(sed -n 's/^last_connected=//p' "$f"); ld=$(sed -n 's/^last_disconnect=//p' "$f")
  t=$(now)
  case "$state" in
    connected)
      if [ $((t - ${checked:-0})) -gt "$SLACK_HEALTH_STALE" ]; then
        printf 'warn\tthe Slack bridge last checked its connection %s ago (stuck? see state/slack.log)\n' "$(slack_ago "$checked" "$t")"
      else printf 'ok\tthe Slack bridge is connected (for %s)\n' "$(slack_ago "$lc" "$t")"; fi ;;
    starting) printf 'warn\tthe Slack bridge is starting (see state/slack.log)\n' ;;
    *) printf 'fail\tthe Slack bridge is disconnected (for %s; last connected %s ago): it keeps retrying and restarts itself; see state/slack.log\n' \
         "$(slack_ago "$ld" "$t")" "$(slack_ago "$lc" "$t")" ;;
  esac
}

slack_ago() {  # <epoch> <now> -> "3m", "2h", "?"
  case "$1" in ''|*[!0-9]*) echo '?'; return ;; esac
  local s=$(($2 - $1))
  if [ $s -lt 120 ]; then echo "${s}s"; elif [ $s -lt 7200 ]; then echo "$((s / 60))m"; else echo "$((s / 3600))h"; fi
}
