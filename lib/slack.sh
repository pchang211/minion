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

slack_update() {  # <channel> <ts> <text> [blocks-json]: edit a message the bot posted
  local body
  body=$(jq -n --arg c "$1" --arg t "$2" --arg x "$3" --argjson b "${4:-null}" \
    '{channel:$c, ts:$t, text:$x} + (if $b != null then {blocks:$b} else {blocks:[]} end)')
  slack_api chat.update "$body" >/dev/null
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
    thread)  # <id> [<channel>:<thread_ts>] [--requester <user>]  bind a worker to a Slack thread
      local id=${1:-} ref='' ch ts attach steer requester=''
      shift || true
      while [ $# -gt 0 ]; do
        case "$1" in
          --requester) requester=${2:-}; shift 2 || shift ;;
          *) [ -z "$ref" ] || die "usage: minion slack thread <id> [<channel>:<thread_ts>] [--requester <user>]"; ref=$1; shift ;;
        esac
      done
      task_exists "$id" || die "usage: minion slack thread <id> [<channel>:<thread_ts>] [--requester <user>]"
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
      [ -n "$requester" ] && slack_dm_requested "$id" "$requester"
      return 0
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
    propose-line) slack_propose_line "$@" ;;   # <id> <line>
    post-line) slack_post_line "$@" ;;         # <id> [--text <line>]
    skip-line) slack_skip_line "$@" ;;         # <id>
    *) die "usage: minion slack reply|post|thread|ask-merge|propose-line|post-line|skip-line ..." ;;
  esac
}

# ---- Review DMs ----
# A task of a kind in SLACK_DM_KINDS (reviews only, for now) also messages the
# owner's DM with the bot when it needs a decision or finishes, wherever it was
# started (terminal, web page, a shared channel): one root message per task
# (slack_dm_ts), later events as replies in its thread, and the root edited to
# say where things stand. The owner answers there; the bridge routes replies in
# that thread to the task. A task whose own thread is already in the DM gets no
# second thread. The supervisor still relays everything in its chat, and
# `minion decide` makes sure only the first answer counts.

slack_dm_ready() { [ -s "$STATE_DIR/slack.dm" ]; }   # the bridge has opened the owner's DM

slack_review_dm_configured() {
  local k
  for k in $(printf '%s' "${SLACK_DM_KINDS:-}" | tr ',' ' '); do [ "$k" = review ] && return 0; done
  return 1
}

slack_dm_wanted() {  # <id>
  [ "$SLACK_ENABLED" = 1 ] || return 1
  [ "$(meta_get "$1" kind)" = review ] || return 1                    # version 1: reviews only
  case "$(meta_get "$1" slack_channel)" in D*) [ -n "$(meta_get "$1" slack_ts)" ] && return 1 ;; esac
  slack_review_dm_configured
}

slack_dm_label() {  # <state>
  case "$1" in
    needs-decision) echo "needs your call" ;;
    blocked) echo "is blocked" ;;
    note) echo "follow-up" ;;
    *) echo "$1" ;;
  esac
}

# The DM text for one status line: what happened and the PR link; no task ids.
slack_dm_text() {  # <id> <state> <message>
  local pr; pr=$(meta_get "$1" review_pr) || pr=''
  case "$3" in *https://github.com/*/pull/[0-9]*) pr='' ;; esac
  printf '*Review %s* · %s%s' "$(slack_dm_label "$2")" "$3" "${pr:+ <$pr>}"
}

# The task's findings.json (written by the worker next to report.md), if it is valid.
review_findings() {  # <id> [require-report]
  local raw
  raw=$(host_run "$(meta_get "$1" host)" "$(meta_get "$1" task_dir)" "${2:-}" <<'EOF' 2>/dev/null
[ "$2" != require-report ] || [ -s "$1/report.md" ] || exit 1
cat "$1/findings.json"
EOF
) || return 1
  [ -n "$raw" ] || return 1
  printf '%s' "$raw" | jq -ces '
    select(length == 1) | .[0] |
    def one_of($xs): . as $v | any($xs[]; . == $v);
    select(type == "object" and (.risk | type) == "string" and (.findings | type) == "array"
      and ((.posted // []) | type) == "array"
      and all(.findings[]; type == "object" and (.n | type) == "number" and .n == (.n | floor)
        and (.sev | one_of(["HIGH", "MEDIUM", "LOW", "NIT"]))
        and (.action | one_of(["decide", "posted", "already_raised", "skipped", "report_only"]))))' 2>/dev/null \
    || { log "findings.json of $1 is not valid; its Slack message is plain text"; return 1; }
}

# The card (Block Kit blocks) for a review's needs-decision or done, from its
# findings.json (lib/review-card.jq); prints nothing when there is none.
slack_dm_card() {  # <id> <state> [refresh]
  local f req ch origin approval= open=false
  case "$2" in needs-decision|done) ;; *) return 0 ;; esac
  f=$(review_findings "$1") || return 0
  req=$(meta_get "$1" requested_by); ch=$(meta_get "$1" slack_channel)
  if [ -n "$req" ]; then origin="requested by <@$req>${ch:+ in <#$ch>}"
  else
    case "$ch" in
      '') origin="started from the terminal or the web page" ;;
      D*) origin="started from your DM" ;;
      *) origin="started from <#$ch>" ;;
    esac
  fi
  review_decision_open "$1" && open=true
  if [ "$2" = done ]; then
    approval=$(meta_get "$1" review_approval)
    # A refreshed card can describe a different commit from the initial result.
    if [ "${3:-}" = refresh ] && [ -n "$approval" ] &&
       ! jq -e --arg head "$(meta_get "$1" review_head)" '.head == $head' >/dev/null <<< "$f"; then
      approval=''
    fi
  fi
  printf '%s' "$f" | jq -c --arg id "$1" --arg st "$2" --arg seq "$(meta_get "$1" dm_seq)" --argjson open "$open" \
    --arg report "$(meta_get "$1" review_report)" --arg approval "$approval" --arg pr "$(meta_get "$1" review_pr)" --arg origin "$origin" -f "$MINION_ROOT/lib/review-card.jq" 2>/dev/null \
    || log "could not render the Slack card for $1; its message is plain text"
}

# Post a DM message (a card when <blocks> is given, falling back to plain text
# when Slack refuses the blocks) and print its ts. A card posted is recorded
# (dm_card_ch, dm_card_ts, dm_card.json), so a decision can edit it.
slack_dm_send() {  # <id> <channel> <thread_ts|-> <text> [blocks]
  local id=$1 ts
  if [ -n "${5:-}" ]; then
    if ts=$(slack_post "$2" "$3" "$4" "$5") && [ -n "$ts" ] && [ "$ts" != null ]; then
      printf '%s\n' "$5" > "$TASKS_DIR/$id/dm_card.json"
      meta_set "$id" dm_card_ch "$2"; meta_set "$id" dm_card_ts "$ts"
      echo "$ts"; return 0
    fi
    log "slack refused the card for $id; posting it as plain text"
  fi
  ts=$(slack_post "$2" "$3" "$4") && [ -n "$ts" ] && [ "$ts" != null ] || return 1
  echo "$ts"
}

# Answers only go to an existing review DM thread and leave its cards alone.
slack_dm_answer() {  # <id> <message>
  local id=$1 ch ts
  [ "$SLACK_ENABLED" = 1 ] || return 1
  ch=$(meta_get "$id" slack_channel); ts=$(meta_get "$id" slack_ts)
  case "$ch:$ts" in
    D*:?*) ;;
    *)
      slack_dm_wanted "$id" && slack_dm_ready || return 1
      ch=$(cat "$STATE_DIR/slack.dm"); ts=$(meta_get "$id" slack_dm_ts)
      [ -n "$ts" ] || return 1
      ;;
  esac
  slack_dm_send "$id" "$ch" "$ts" "$(slack_dm_text "$id" answer "$2")" >/dev/null ||
    { warn "could not send the Slack answer for $id"; return 1; }
}

# Post <text> (or its card) in the task's DM thread, or as its root when it has
# none yet. A reply first marks the earlier message with where things stand now.
slack_dm_post() {  # <id> <text> <now> [blocks]
  local id=$1 ch ts new
  ch=$(cat "$STATE_DIR/slack.dm"); ts=$(meta_get "$id" slack_dm_ts)
  [ -z "$ts" ] || slack_dm_now "$id" "$3"
  new=$(slack_dm_send "$id" "$ch" "${ts:--}" "$2" "${4:-}") || return 1
  if [ -z "$ts" ]; then
    meta_set "$id" slack_dm_ts "$new"
    meta_set "$id" slack_dm_root "$(printf '%s' "$2" | tr '\n' ' ')"
  fi
}

# Say where things stand now on the task's latest card (its checkboxes and
# buttons removed, "Now: <text>" added), or else on its plain DM root.
slack_dm_now() {  # <id> <text> [fresh blocks]
  local f="$TASKS_DIR/$1/dm_card.json" ts blocks
  [ -n "$2" ] || return 0
  ts=$(meta_get "$1" dm_card_ts)
  if [ -s "$f" ] && [ -n "$ts" ]; then
    if blocks=$(jq -c --arg now "Now: $2" '[.[] | select(.type != "actions" and .block_id != "hint")]
      + [{type: "context", block_id: "now", elements: [{type: "mrkdwn", text: ($now | gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub(">"; "&gt;"))}]}]' <<< "${3:-$(cat "$f")}") \
      && slack_update "$(meta_get "$1" dm_card_ch)" "$ts" "Review: now $2" "$blocks"; then
        [ -z "${3:-}" ] || printf '%s\n' "$3" > "$f"
    else
      warn "could not update the Slack card for $1"
    fi
    return 0
  fi
  ts=$(meta_get "$1" slack_dm_ts); [ -n "$ts" ] && slack_dm_ready || return 0
  slack_update "$(cat "$STATE_DIR/slack.dm")" "$ts" "$(meta_get "$1" slack_dm_root)
Now: $2" || warn "could not update the Slack DM for $1"
}

# Refresh the existing finished card in place from the latest findings.
slack_dm_refresh() {  # <id>
  local blocks=''
  if [ -n "$(meta_get "$1" dm_card_ts)" ]; then blocks=$(slack_dm_card "$1" done refresh); fi
  slack_dm_now "$1" done "$blocks"
}

# A review whose own thread is the user's DM: its decision and result go there
# as cards (in place of the plain mirror). Fails when there is no card to post.
slack_dm_inline() {  # <id> <state> <message> <follow-up 0|1>
  local id=$1 blocks
  [ "$SLACK_ENABLED" = 1 ] && [ "$(meta_get "$id" kind)" = review ] || return 1
  case "$(meta_get "$id" slack_channel)" in D*) ;; *) return 1 ;; esac
  if [ "$4" = 1 ]; then
    slack_dm_refresh "$id"
    return 1   # Let the watcher post the answer through the plain mirror.
  fi
  blocks=$(slack_dm_card "$id" "$2"); [ -n "$blocks" ] || return 1
  slack_dm_now "$id" "$(slack_dm_label "$2")"
  slack_dm_send "$id" "$(meta_get "$id" slack_channel)" "$(meta_get "$id" slack_ts)" "$(slack_status_text "$id" "$2" "$3")" "$blocks" >/dev/null
}

slack_dm_post_event() {  # <id> <state|followup-state> <message> <now>
  local id=$1 st=$2 msg=$3 now=$4 blocks=''
  case "$st" in
    followup-*) st=${st#followup-}; slack_dm_refresh "$id"; now='' ;;
    *) blocks=$(slack_dm_card "$id" "$st") ;;
  esac
  slack_dm_post "$id" "$(slack_dm_text "$id" "$st" "$msg")" "$now" "$blocks"
}

# One status line to the DM. On failure it is kept (dm_pending) for the watcher
# to retry. Returns 0 only when it was posted.
slack_dm_event() {  # <id> <state> <message> <follow-up 0|1>
  local id=$1 st=$2 now
  slack_dm_ready || return 1     # the bridge never ran: nothing to retry (minion doctor warns)
  case "$2" in needs-decision) now="needs your call (see the latest reply)" ;; *) now="$(slack_dm_label "$2"): $3" ;; esac
  [ "$4" != 1 ] || st="followup-$st"
  meta_set "$id" dm_tries 0
  if slack_dm_post_event "$id" "$st" "$3" "$now"; then meta_set "$id" dm_pending ''; return 0; fi
  meta_set "$id" dm_pending "$st|$3"
  return 1
}

# The watcher, each round: retry a DM that failed, three times, then tell the supervisor.
slack_dm_retry() {  # <id>
  local id=$1 p st tries
  p=$(meta_get "$id" dm_pending); [ -n "$p" ] || return 0
  st=${p%%|*}
  if slack_dm_post_event "$id" "$st" "${p#*|}" "$(slack_dm_label "${st#followup-}")"; then
    meta_set "$id" dm_pending ''; return 0
  fi
  tries=$(meta_get "$id" dm_tries); tries=$(( ${tries:-0} + 1 )); meta_set "$id" dm_tries "$tries"
  if [ "$tries" -ge 3 ]; then
    meta_set "$id" dm_pending ''
    sup_post "[$id] watcher: could not send the user's Slack DM about this review's ${st#followup-} line (Slack refused it $((tries + 1)) times; see state/watch.err). Handle it here as usual."
  fi
}

# A review someone else asked for: tell the owner at once, in the DM thread its
# results will follow in, with a link to where it was asked.
slack_dm_requested() {  # <id> <user>
  local id=$1 who=$2 ch ts pr
  who=${who#<@}; who=${who%>}; who=${who%%|*}
  case "$who" in ''|*[!A-Z0-9]*) warn "not a Slack user id: $2"; return 0 ;; esac
  [ "$who" != "${SLACK_OWNER_ID:-}" ] || return 0
  meta_set "$id" requested_by "$who"
  slack_dm_wanted "$id" && slack_dm_ready || return 0
  [ -z "$(meta_get "$id" slack_dm_ts)" ] || return 0
  ch=$(meta_get "$id" slack_channel); ts=$(meta_get "$id" slack_ts); pr=$(meta_get "$id" review_pr)
  local next="what it finds, and any call for you, will follow in this thread."
  [ "$(meta_get "$id" review_report)" != 1 ] || next="the review report will follow in this thread."
  slack_dm_post "$id" "<@$who> asked for a review of <$pr> in <#$ch> (<https://slack.com/archives/$ch/p${ts//./}|their thread>). I'm on it; ${next}" "" \
    || warn "could not DM the owner about $id"
}

# ---- A quiet review's result line in its shared thread ----
# Nothing goes to a shared thread without the owner's approval. The supervisor
# drafts the one result line and proposes it: it is stored (thread_line) and, with
# review DMs on, shown in the review's DM thread with Post to thread / Don't post
# buttons. The owner's approval (a button, a "thread: <own words>" reply there, or
# the word in the supervisor's chat) posts it once (thread_line_done=posted|skipped);
# whichever comes second is refused with exit 3. It works on a cleaned-up task too,
# so the buttons keep working after minion done.

slack_line_task() {  # <id>: a review bound to a shared thread, or die
  task_exists "$1" || die "no task $1"
  [ "$(meta_get "$1" kind)" = review ] && [ -n "$(meta_get "$1" slack_ts)" ] \
    && case "$(meta_get "$1" slack_channel)" in D*|'') false ;; *) true ;; esac \
    || die "$1 is not a review in a shared Slack thread; reply there with: minion slack reply <channel>:<thread_ts> <text>"
}

slack_line_refuse_done() {  # <id>: exit 3 when the line was already posted or skipped
  local d; d=$(meta_get "$1" thread_line_done)
  [ -n "$d" ] || return 0
  printf 'already %s from %s at %s\n' "${d%%|*}" "$(printf '%s' "$d" | cut -d'|' -f2)" "$(printf '%s' "$d" | cut -d'|' -f3)" >&2
  exit 3
}

# Edit the proposal in the DM: buttons gone, what happened shown.
slack_line_settle() {  # <id> <text>
  local ts; ts=$(meta_get "$1" thread_line_ts)
  [ -n "$ts" ] && slack_dm_ready || return 0
  slack_update "$(cat "$STATE_DIR/slack.dm")" "$ts" "$2" || warn "could not update the result line proposal for $1"
}

slack_propose_line() {  # <id> <line>
  local id=${1:-} line=${2:-} ch ts blocks esc
  [ -n "$id" ] && [ -n "$line" ] || die "usage: minion slack propose-line <id> \"<line>\""
  slack_line_task "$id"; slack_line_refuse_done "$id"
  line=$(printf '%s' "$line" | tr '\n' ' ')
  meta_set "$id" thread_line "$line"
  if slack_dm_wanted "$id" && slack_dm_ready; then
    ch=$(meta_get "$id" slack_channel); ts=$(meta_get "$id" slack_ts)
    esc=$(printf '%s' "$line" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g')
    blocks=$(jq -nc --arg id "$id" --arg where "<https://slack.com/archives/$ch/p${ts//./}|the thread in <#$ch>>" --arg line "$esc" '[
      {type: "section", text: {type: "mrkdwn", text: ("Post this result in \($where)?\n>" + $line)}},
      {type: "actions", elements: [
        {type: "button", style: "primary", text: {type: "plain_text", text: "Post to thread"}, action_id: "minion_line_post", value: $id},
        {type: "button", text: {type: "plain_text", text: "Don'"'"'t post"}, action_id: "minion_line_skip", value: $id}]},
      {type: "context", elements: [{type: "mrkdwn", text: "Or reply here with `thread: <your own wording>` to post that instead."}]}]')
    ts=$(slack_post "$(cat "$STATE_DIR/slack.dm")" "$(meta_get "$id" slack_dm_ts)" "Post this result in the shared thread? $line" "$blocks") \
      && [ -n "$ts" ] && [ "$ts" != null ] && meta_set "$id" thread_line_ts "$ts" \
      || warn "could not show the proposed line in the user's Slack DM"
  fi
  if [ -n "$(meta_get "$id" thread_line_ts)" ]; then echo "proposed (also in the user's Slack DM, with Post to thread / Don't post)"
  else echo "proposed"; fi
}

slack_post_line() {  # <id> [--text <line>]
  local id=${1:-} text='' from=${MINION_FROM:-cli}
  [ -n "$id" ] || die "usage: minion slack post-line <id> [--text \"<line>\"]"
  shift
  case "${1:-}" in --text) text=${2:-}; [ -n "$text" ] || die "usage: minion slack post-line <id> [--text \"<line>\"]" ;; '') ;; *) die "usage: minion slack post-line <id> [--text \"<line>\"]" ;; esac
  slack_line_task "$id"
  [ -n "$text" ] || text=$(meta_get "$id" thread_line)
  [ -n "$text" ] || die "no line proposed for $id yet (minion slack propose-line)"
  text=$(printf '%s' "$text" | tr '\n' ' ')
  slack_line_lock "$id"; slack_line_refuse_done "$id"
  slack_post "$(meta_get "$id" slack_channel)" "$(meta_get "$id" slack_ts)" "$text" >/dev/null || die "posting to the thread failed; nothing recorded"
  meta_set "$id" thread_line_done "posted|$from|$(date +%H:%M)"
  [ "$from" = cli ] || sup_post "[$id] result line posted to the shared Slack thread (from $from): $text"
  slack_line_settle "$id" "Posted to the shared thread: $text"
  echo "posted"
}

slack_skip_line() {  # <id>
  local id=${1:-} from=${MINION_FROM:-cli}
  [ -n "$id" ] || die "usage: minion slack skip-line <id>"
  slack_line_task "$id"; slack_line_lock "$id"; slack_line_refuse_done "$id"
  meta_set "$id" thread_line_done "skipped|$from|$(date +%H:%M)"
  [ "$from" = cli ] || sup_post "[$id] result line not posted to the shared Slack thread: the user chose not to (from $from)"
  slack_line_settle "$id" "Not posted to the shared thread."
  echo "skipped"
}

slack_line_lock() {  # <id>: one post-line or skip-line at a time (button and chat together)
  local lock="$TASKS_DIR/$1/line.lock" i=0
  until mkdir "$lock" 2>/dev/null; do
    i=$((i + 1)); [ "$i" -lt 50 ] || die "another answer about $1's result line is being recorded; try again"
    sleep 0.1
  done
  # shellcheck disable=SC2064   # expanded now: the path is gone by the time the shell exits
  trap "rmdir $(shq "$lock") 2>/dev/null" EXIT
}

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# Is <text> a review's answer (post: <numbers> | post: none)?
is_post_answer() { case "$(lower "$1" | sed 's/^[[:space:]]*//')" in post:*) return 0 ;; esac; return 1; }

# The order matters: an old card is stale even when the current question has
# an answer, and a duplicate still gets the original answer after the state moves on.
decide_guard() {  # <id> <requested seq> <current seq> <previous answer> <state>
  local id=$1 seq=$2 cur=$3 prev=$4 state=$5
  [ -z "$seq" ] || [ "$seq" = "$cur" ] || die "that question is out of date: $id has asked a newer one since"
  if [ -n "$prev" ]; then
    printf 'already answered from %s at %s: %s\n' "${prev%%|*}" "$(printf '%s' "$prev" | cut -d'|' -f3)" "$(printf '%s' "$prev" | cut -d'|' -f4-)" >&2
    return 3
  fi
  [ "$state" = needs-decision ] || die "$id is not waiting for a decision (it is $state)"
}

review_decision_open() {  # <id>
  local seq
  [ "$(meta_get "$1" state)" = needs-decision ] || return 1
  seq=$(meta_get "$1" dm_seq)
  [ -z "$(meta_get "$1" "decided_${seq:-0}")" ]
}

# A review's answer to its needs-decision, from wherever the user gave it (a DM
# button or reply, an @mention in the shared thread, the supervisor's chat, the
# web page). The first answer to each question (dm_seq, counted by the watcher)
# is recorded and sent to the worker; any later one is refused with exit 3.
cmd_decide() {  # <id> <answer> --from <where> [--seq <n>] [--words <text>]
  local usage="usage: minion decide <id> \"post: <numbers>|post: none\" --from <where> [--words <user's words>] [--seq <n>]"
  local id=${1:-} answer=${2:-} from='' seq='' words='' cur prev lock i msg
  [ $# -ge 2 ] || die "$usage"
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --from) from=${2:-}; shift 2 || die "$usage" ;;
      --seq) seq=${2:-}; shift 2 || die "$usage" ;;
      --words) words=${2:-}; shift 2 || die "$usage" ;;
      *) die "$usage" ;;
    esac
  done
  [ -n "$id" ] && [ -n "$answer" ] && [ -n "$from" ] || die "$usage"
  task_exists "$id" || die "no task $id"
  [ "$(meta_get "$id" kind)" = review ] || die "$id is not a review; steer it with: minion send $id \"<text>\""
  answer=$(printf '%s' "$answer" | tr '\n' ' ' | sed 's/^[[:space:]]*//'); words=$(printf '%s' "$words" | tr '\n' ' ')
  is_post_answer "$answer" || die "a review's answer is \"post: <numbers>\" (with any edits) or \"post: none\""
  # One answer at a time: the bridge and the supervisor may answer together.
  lock="$TASKS_DIR/$id/decide.lock"; i=0
  until mkdir "$lock" 2>/dev/null; do
    i=$((i + 1)); [ "$i" -lt 50 ] || die "another answer to $id is being recorded; try again"
    sleep 0.1
  done
  # shellcheck disable=SC2064   # expanded now: $lock is local, gone by the time the shell exits
  trap "rmdir $(shq "$lock") 2>/dev/null" EXIT
  cur=$(meta_get "$id" dm_seq); cur=${cur:-0}
  prev=$(meta_get "$id" "decided_$cur")
  decide_guard "$id" "$seq" "$cur" "$prev" "$(meta_get "$id" state)" || exit "$?"
  meta_set "$id" "decided_$cur" "$from|$(now)|$(date +%H:%M)|$answer"
  msg="$answer (user via $from)"
  [ -n "$words" ] && [ "$words" != "$answer" ] && msg="$answer (user via $from: '$words')"
  if ! ( send_worker "$id" "$msg" ) >/dev/null; then
    meta_set "$id" "decided_$cur" ''
    die "could not deliver the answer to $id; nothing was recorded, so it can be given again"
  fi
  [ "$from" = supervisor ] || sup_post "[$id] decided from $from: $answer"
  [ "$SLACK_ENABLED" = 1 ] && slack_dm_now "$id" "decided ($from, $(date +%H:%M)): $answer; posting…"
  echo "decided: sent \"$answer\" to $id"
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
