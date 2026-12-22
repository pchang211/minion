#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

# Review DMs: a review's decisions and results also reach the owner's DM, one thread per review
# (the root first, later lines as replies, the root edited to say where things stand).
echo DOWN > "$MINION_HOME/state/slack.dm"
RDMETA() {  # <id> [<extra meta lines>]: a review of PR 5, waiting, local, with a task folder
  mkdir -p "$MINION_HOME/tasks/$1" "$T/rdtask/$1/inbox"
  printf 'id=%s\nkind=review\nproject=demo\nhost=local\nmode=interactive\nreview_pr=https://github.com/example/demo/pull/5\nstate=working\ntask_dir=%s\ncreated=1\n%s' "$1" "$T/rdtask/$1" "${2:-}" > "$MINION_HOME/tasks/$1/meta"
}
RDM() { sed -n "s/^$2=//p" "$MINION_HOME/tasks/$1/meta" | tail -n 1; }
# A stand-in Slack: posts print a ts (50.<line>) like chat.postMessage; edits are flattened to one line.
DMLIB() { DM="$T/dm.slack" LIB eval "SLACK_ENABLED=1; slack_post() { n=\$(( \$(cat \"\$DM\" 2>/dev/null | wc -l) + 1 )); printf 'post|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" >> \"\$DM\"; echo 50.\$n; }; slack_update() { printf 'update|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$(printf '%s' \"\$3\" | tr '\n' '~')\" >> \"\$DM\"; }; $1"; }
RDQ="needs-decision: review of https://github.com/example/demo/pull/5: risk MEDIUM; posted 0 comment(s). Your call: #1 LOW api/x.py:40 retries forever. Reply in this thread \"post: 1\" or \"post: none\"."
RDMETA rd1 'slack_channel=CREV
slack_ts=8.1
'
DMLIB "handle_status_line rd1 '1 $RDQ'"
check "a quiet review's needs-decision starts one DM thread for it, and nothing in the shared thread" '[ "$(cat "$T/dm.slack")" = "post|DOWN|-|*Review needs your call* · ${RDQ#needs-decision: }" ] && [ "$(RDM rd1 slack_dm_ts)" = 50.1 ]'
check "... the supervisor's line says it went to the DM as well" 'grep -rqF "[rd1] $RDQ [quiet: not posted to the shared Slack thread CREV:8.1; sent to the user'"'"'s Slack DM]" "$MINION_HOME/supervisor/inbox"'
check "... and each question a review asks is numbered" '[ "$(RDM rd1 dm_seq)" = 1 ]'
DMLIB "meta_set rd1 decided_1 'cli|1|10:00|post: 1'; handle_status_line rd1 '2 done: posted 1 more comment(s) (https://github.com/example/demo/pull/5#pullrequestreview-9)'"
check "its later lines are replies in that thread, and the root says where things stand" '[ "$(sed -n 3p "$T/dm.slack")" = "post|DOWN|50.1|*Review done* · posted 1 more comment(s) (https://github.com/example/demo/pull/5#pullrequestreview-9)" ] && sed -n 2p "$T/dm.slack" | grep -qF "update|DOWN|50.1|*Review needs your call* · review of https://github.com/example/demo/pull/5: risk MEDIUM;" && sed -n 2p "$T/dm.slack" | grep -qF "~Now: done: posted 1 more comment(s)"'
RDMETA rd2
: > "$T/dm.slack"; DMLIB "handle_status_line rd2 '3 done: risk LOW; no concerns found'"
check "a review started from the terminal (no thread) DMs its result too, with the PR link" '[ "$(cat "$T/dm.slack")" = "post|DOWN|-|*Review done* · risk LOW; no concerns found <https://github.com/example/demo/pull/5>" ] && grep -rqF "[rd2] done: risk LOW; no concerns found [sent to the user'"'"'s Slack DM]" "$MINION_HOME/supervisor/inbox"'
RDMETA rd3 'slack_channel=D3
slack_ts=8.1
'
: > "$T/dm.slack"; DMLIB "handle_status_line rd3 '4 done: risk LOW; no concerns found'"
check "a review whose thread is already the DM gets no second thread" '[ "$(cat "$T/dm.slack")" = "post|D3|8.1|*rd3* · done: risk LOW; no concerns found <https://github.com/example/demo/pull/5>" ] && [ -z "$(RDM rd3 slack_dm_ts)" ]'
RDMETA rd4; sed 's/^kind=review$/kind=ship/; s/rd4/rd5/' "$MINION_HOME/tasks/rd4/meta" > "$T/rd5.meta"; mkdir -p "$MINION_HOME/tasks/rd5"; mv "$T/rd5.meta" "$MINION_HOME/tasks/rd5/meta"
: > "$T/dm.slack"; DMLIB "SLACK_DM_KINDS=; handle_status_line rd4 '5 done: risk LOW; no concerns found'; SLACK_DM_KINDS=review; handle_status_line rd5 '6 done: shipped'"
check "SLACK_DM_KINDS= turns it off, and ship tasks send nothing to the DM" '[ ! -s "$T/dm.slack" ] && [ -z "$(RDM rd4 slack_dm_ts)" ] && [ -z "$(RDM rd5 slack_dm_ts)" ]'
check "it is on by default, for reviews only" 'grep -q "^SLACK_DM_KINDS=review " "$MINION_HOME/config"'
# A review someone else asked for: the owner hears at once, in the thread its results follow in
RDMETA rd6
: > "$T/dm.slack"; DMLIB ". \"\$MINION_ROOT/lib/slack.sh\"; SLACK_BOT_TOKEN=x; SLACK_OWNER_ID=UOWN; slack_post() { n=\$(( \$(cat \"\$DM\" | wc -l) + 1 )); printf 'post|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" >> \"\$DM\"; echo 50.\$n; }; cmd_slack thread rd6 CREV:9.1 --requester '<@U2>' >/dev/null"
check "a review requested by someone else DMs the owner at start: who asked, the PR, a link to the thread" '[ "$(sed -n 2p "$T/dm.slack")" = "post|DOWN|-|<@U2> asked for a review of <https://github.com/example/demo/pull/5> in <#CREV> (<https://slack.com/archives/CREV/p91|their thread>). I'"'"'m on it; what it finds, and any call for you, will follow in this thread." ] && [ "$(RDM rd6 slack_dm_ts)" = 50.2 ] && [ "$(RDM rd6 requested_by)" = U2 ]'
RDMETA rd7
: > "$T/dm.slack"; DMLIB ". \"\$MINION_ROOT/lib/slack.sh\"; SLACK_BOT_TOKEN=x; SLACK_OWNER_ID=UOWN; slack_post() { printf 'post|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" >> \"\$DM\"; echo 50.1; }; cmd_slack thread rd7 CREV:9.2 --requester UOWN >/dev/null"
check "... but not one the owner asked for" '[ "$(wc -l < "$T/dm.slack" | tr -d " ")" = 1 ] && [ -z "$(RDM rd7 slack_dm_ts)" ]'
# Slack refusing the DM: kept, retried by the watcher, then the supervisor is told
RDMETA rd8
DMLIB "slack_post() { return 1; }; handle_status_line rd8 '7 done: risk LOW; no concerns found'"
check "a DM Slack refused is kept for the watcher to retry, and the supervisor's line does not claim it was sent" '[ "$(RDM rd8 dm_pending)" = "done|risk LOW; no concerns found" ] && grep -rqF "[rd8] done: risk LOW; no concerns found" "$MINION_HOME/supervisor/inbox" && ! grep -rqF "[rd8] done: risk LOW; no concerns found [sent" "$MINION_HOME/supervisor/inbox"'
DMLIB "slack_post() { return 1; }; slack_dm_retry rd8; slack_dm_retry rd8"
check "... it is retried each round" '[ "$(RDM rd8 dm_tries)" = 2 ] && [ -n "$(RDM rd8 dm_pending)" ] && ! grep -rq "^\[rd8\] watcher: could not send" "$MINION_HOME/supervisor/inbox"'
DMLIB "slack_post() { return 1; }; slack_dm_retry rd8"
check "... and after three retries the supervisor is told to handle it" '[ -z "$(RDM rd8 dm_pending)" ] && grep -rq "^\[rd8\] watcher: could not send the user.s Slack DM about this review.s done line" "$MINION_HOME/supervisor/inbox"'
RDMETA rd9
DMLIB "slack_post() { return 1; }; handle_status_line rd9 '8 done: risk LOW; no concerns found'"
: > "$T/dm.slack"; DMLIB "slack_dm_retry rd9"
check "... a retry that gets through posts it and clears it" '[ "$(cat "$T/dm.slack")" = "post|DOWN|-|*Review done* · risk LOW; no concerns found <https://github.com/example/demo/pull/5>" ] && [ -z "$(RDM rd9 dm_pending)" ]'
# minion decide: the first answer to each question wins, from anywhere
RDMETA rda
LIB handle_status_line rda "9 $RDQ"
RDIN() { cat "$T/rdtask/rda/inbox/"*.msg 2>/dev/null; }
"$M" decide rda "post: 1" --from slack-dm --words "post 1 please" > "$T/rd.out" 2>&1; rc=$?
check "minion decide sends the first answer to the worker, with where and how the user said it" '[ $rc = 0 ] && [ "$(RDIN)" = "post: 1 (user via slack-dm: '"'"'post 1 please'"'"')" ] && grep -q "^decided: sent" "$T/rd.out"'
check "... records it, and tells the supervisor so it stops asking" 'RDM rda decided_1 | grep -q "^slack-dm|[0-9]*|[0-9][0-9]:[0-9][0-9]|post: 1$" && grep -rqF "[rda] decided from slack-dm: post: 1" "$MINION_HOME/supervisor/inbox"'
"$M" decide rda "post: none" --from supervisor --words "none" > "$T/rd.out" 2>&1; rc=$?
check "a second answer is refused with exit 3 and what was answered first, and sends nothing" '[ $rc = 3 ] && grep -q "already answered from slack-dm at [0-9:]*: post: 1" "$T/rd.out" && [ "$(ls "$T/rdtask/rda/inbox/" | grep -c msg)" = 1 ]'
"$M" send rda "post: 2" > "$T/rd.out" 2>&1; rc=$?
check "minion send of a review's post: answer goes through the same guard" '[ $rc = 3 ] && grep -q "already answered" "$T/rd.out" && [ "$(ls "$T/rdtask/rda/inbox/" | grep -c msg)" = 1 ]'
"$M" send rda "why #3?" >/dev/null 2>&1
check "... other steering still goes straight to the worker" '[ "$(ls "$T/rdtask/rda/inbox/" | grep -c msg)" = 2 ]'
LIB handle_status_line rda "10 $RDQ"
check "a re-review's new question is numbered after the first" '[ "$(RDM rda dm_seq)" = 2 ]'
"$M" decide rda "post: 1" --from slack-dm --seq 1 > "$T/rd.out" 2>&1; rc=$?
check "an answer to the older question is refused as out of date" '[ $rc != 0 ] && [ $rc != 3 ] && grep -q "out of date" "$T/rd.out" && [ "$(ls "$T/rdtask/rda/inbox/" | grep -c msg)" = 2 ]'
MINION_FROM=web "$M" send rda "post: none" > "$T/rd.out" 2>&1; rc=$?
check "... while the new question takes a new answer, from the web page too" '[ $rc = 0 ] && grep -rqx "post: none (user via web)" "$T/rdtask/rda/inbox/" && [ "$(ls "$T/rdtask/rda/inbox/" | grep -c msg)" = 3 ]'
check "minion decide refuses other kinds, tasks not asking, and answers that are not post:" '! "$M" decide rd5 "post: 1" --from cli 2>/dev/null && ! "$M" decide rd2 "post: 1" --from cli 2>/dev/null && ! "$M" decide rda "yes" --from cli 2>/dev/null && ! "$M" decide rda "post: 1" 2>/dev/null'
check "the supervisor contract relays reviews in chat even when the DM went out, and answers with minion decide" 'A=$MINION_HOME/supervisor/AGENTS.md; grep -q "^## Review DMs" "$A" && grep -q "even when the DM went out" "$A" && grep -q "minion decide <id> \"post: 2,5\" --from supervisor" "$A" && grep -q "decided from <where>" "$A" && ! grep -q "minion send <id> \"post:" "$A" && grep -q -- "--requester <@user>" "$A"'
# A chat answer and a button answer contend for the same on-disk lock. Hold
# it until both CLI processes have attempted to acquire it, then release it.
RDMETA race
LIB handle_status_line race "11 $RDQ"
race_lock="$MINION_HOME/tasks/race/decide.lock"
mkdir -p "$T/race-bin" "$race_lock"
cat > "$T/race-bin/mkdir" <<'EOF'
#!/bin/bash
case "${1:-}" in */race/decide.lock) touch "$TEST_DECIDE_GATE/$TEST_DECIDE_FROM" ;; esac
exec /bin/mkdir "$@"
EOF
chmod +x "$T/race-bin/mkdir"

race_decide() {
  local from=$1 answer=$2 rc=0
  PATH="$T/race-bin:$PATH" TEST_DECIDE_GATE="$T" TEST_DECIDE_FROM="$from" \
    "$M" decide race "$answer" --from "$from" --seq 1 > "$T/race-$from.out" 2>&1 || rc=$?
  echo "$rc" > "$T/race-$from.rc"
}
race_decide slack-dm 'post: 1' & button=$!
race_decide supervisor 'post: none' & chat=$!
wait_for 4 '[ -e "$T/slack-dm" ] && [ -e "$T/supervisor" ]'
check "two decision channels really contend for the same question" \
  '[ -e "$T/slack-dm" ] && [ -e "$T/supervisor" ] && [ ! -e "$T/race-slack-dm.rc" ] && [ ! -e "$T/race-supervisor.rc" ]'
rmdir "$race_lock"
wait "$button" "$chat"
check "only one of two simultaneous decisions is recorded and sent" \
  '[ "$(sort "$T/race-slack-dm.rc" "$T/race-supervisor.rc" | paste -sd " " -)" = "0 3" ] &&
   grep -q "^already answered from " "$T/race-slack-dm.out" "$T/race-supervisor.out" &&
   [ "$(find "$T/rdtask/race/inbox" -name "*.msg" | wc -l | tr -d " ")" = 1 ] &&
   [ "$(grep -c "^decided_1=" "$MINION_HOME/tasks/race/meta")" = 1 ]'

# Review cards: built from the worker's findings.json, with checkboxes and Post buttons
FINDINGS() {  # <id> <number of findings to decide>: a findings.json like a worker writes
  jq -n --argjson k "$2" '{pr: "https://github.com/example/demo/pull/5", title: "Retry <jobs> & more", author: "dev1", head: "abc1234",
    risk: "MEDIUM", risk_reason: "Touches the job runner.", posted: [{url: "https://github.com/example/demo/pull/5#pullrequestreview-1", findings: [1]}],
    findings: ([{n: 1, sev: "HIGH", conf: "high", where: "a.py:1", what: "x", comment: "c", action: "posted"},
                {n: 2, sev: "HIGH", conf: "high", where: "db/m.py:12", what: "drops the index", comment: "", action: "already_raised", raised_by: "dev2"},
                {n: 4, sev: "NIT", conf: "low", where: "b.py:2", what: "naming", comment: "", action: "already_raised", raised_by: "dev3"}]
               + [range($k) | {n: (. * 3 + 3), sev: "LOW", conf: "high", where: "api/u.py:\(. + 40)", what: "retries <forever>", comment: "Cap it.", action: "decide"}])}' > "$T/rdtask/$1/findings.json"
}
# A stand-in Slack that records blocks: posts print a ts; "post|ch|thread|text|blocks", "update|ch|ts|blocks".
CARDLIB() { DM="$T/card.slack" LIB eval "SLACK_ENABLED=1; slack_post() { n=\$(( \$(cat \"\$DM\" 2>/dev/null | wc -l) + 1 )); printf 'post|%s|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" \"\${4:-}\" >> \"\$DM\"; echo 60.\$n; }; slack_update() { printf 'update|%s|%s|%s\n' \"\$1\" \"\$2\" \"\${4:-}\" >> \"\$DM\"; }; $1"; }
CARD() { sed -n "${1}p" "$T/card.slack" | cut -d'|' -f5-; }   # the blocks of line <n>
RDMETA rdc; FINDINGS rdc 2
: > "$T/card.slack"; CARDLIB "handle_status_line rdc '11 $RDQ'"
check "a review's decision reaches the DM as a card: title, PR link, who asked or where, risk, what was posted" 'CARD 1 | jq -e ".[0].text.text == \"Review: Retry <jobs> & more\" and (.[1].elements[0].text | startswith(\"<https://github.com/example/demo/pull/5|example/demo#5> · by dev1 · started from the terminal or the web page\")) and (.[2].text.text | contains(\"*Risk: MEDIUM* — Touches the job runner.\") and contains(\"Posted 1 comment(s): <https://github.com/example/demo/pull/5#pullrequestreview-1|review>\"))" >/dev/null'
check "... one section per finding to decide, with severity, confidence, place, what goes wrong (escaped) and the draft" 'CARD 1 | jq -e "[.[] | select(.type == \"section\" and (.text.text | startswith(\"*#\")))] | length == 2 and (.[0].text.text == \"*#3 LOW* · high confidence · \`api/u.py:40\`\nretries &lt;forever&gt;\n> Draft: Cap it.\")" >/dev/null'
check "... checkboxes for them, and Post selected / Post all / Post none for this question" 'CARD 1 | jq -e "([.[] | select(.block_id == \"pick\") | .elements[0].options[].value] == [\"3\", \"6\"]) and ([.[] | select(.block_id == \"answer\") | .elements[] | [.action_id, .value]] == [[\"minion_post_selected\", \"rdc:1\"], [\"minion_post_all\", \"rdc:1:3,6\"], [\"minion_post_none\", \"rdc:1\"]])" >/dev/null'
check "... and the findings others already raised: serious ones named, minor ones counted" 'CARD 1 | jq -e "any(.[]; .type == \"context\" and .elements[0].text == \"Already raised by others: #2 HIGH \`db/m.py:12\`: drops the index (raised by dev2) · +1 minor\")" >/dev/null && [ "$(RDM rdc dm_card_ts)" = 60.1 ] && [ -s "$MINION_HOME/tasks/rdc/dm_card.json" ]'
: > "$T/card.slack"; CARDLIB 'slack_dm_now rdc "decided (slack-dm, 10:00): post: 3; posting…"'
check "a decision edits the card: buttons and checkboxes gone, the answer shown" '[ "$(cut -d"|" -f1-3 "$T/card.slack")" = "update|DOWN|60.1" ] && cut -d"|" -f4- "$T/card.slack" | jq -e "(map(.type) | index(\"actions\")) == null and .[-1].elements[0].text == \"Now: decided (slack-dm, 10:00): post: 3; posting…\" and any(.[]; .block_id == \"footer\")" >/dev/null'
RDMETA rdd; FINDINGS rdd 12
: > "$T/card.slack"; CARDLIB "handle_status_line rdd '12 $RDQ'"
check "more than 10 findings to decide: 10 checkboxes, the rest by reply, Post all takes every one" 'CARD 1 | jq -e "([.[] | select(.block_id == \"pick\") | .elements[0].options | length] == [10]) and any(.[]; .type == \"context\" and .elements[0].text == \"+2 more: reply with their numbers\") and ([.[] | select(.block_id == \"answer\") | .elements[1].value] == [\"rdd:1:3,6,9,12,15,18,21,24,27,30,33,36\"]) and length <= 50" >/dev/null'
RDMETA rde; echo '{"risk": "LOW", "findings": [{"n": "1", "sev": "LOW", "action": "decide"}]}' > "$T/rdtask/rde/findings.json"
: > "$T/card.slack"; CARDLIB "handle_status_line rde '13 $RDQ'"
check "an invalid findings.json falls back to the plain line" '[ "$(cat "$T/card.slack")" = "post|DOWN|-|*Review needs your call* · ${RDQ#needs-decision: }|" ] && grep -q "findings.json of rde is not valid" "$MINION_HOME/state/minion.log"'
RDMETA rdf; FINDINGS rdf 1
: > "$T/card.slack"; CARDLIB 'slack_post() { [ -n "${4:-}" ] && return 1; printf "post|%s|%s|%s|\n" "$1" "$2" "$3" >> "$DM"; echo 61.1; }; handle_status_line rdf "14 done: risk LOW; posted 1 comment(s)"'
check "a card Slack refuses is posted again as plain text" '[ "$(cat "$T/card.slack")" = "post|DOWN|-|*Review done* · risk LOW; posted 1 comment(s) <https://github.com/example/demo/pull/5>|" ] && [ "$(RDM rdf slack_dm_ts)" = 61.1 ] && [ -z "$(RDM rdf dm_card_ts)" ]'
# First completion still gets a card. Subsequent answers only refresh that card
# and use plain replies, whether the DM was opened by minion or bound directly.
RDMETA rdh 'slack_channel=CREV
slack_ts=8.2
'
printf '%s\n' '{"risk":"LOW","findings":[],"posted":[]}' > "$T/rdtask/rdh/findings.json"
: > "$T/card.slack"; CARDLIB "handle_status_line rdh '16 done: no concerns found'"
check "a finished review with no comments says so on its first result card" '[ "$(cut -d"|" -f1-3 "$T/card.slack")" = "post|DOWN|-" ] && CARD 1 | jq -e ".[2].text.text == \"*Risk: LOW*\\nNo comments posted\"" >/dev/null'
FINDINGS rdh 0
CARDLIB "handle_status_line rdh '17 done: I found another concern.'"
check "a repeated done refreshes the original card from the latest findings and replies without blocks" '
  [ "$(sed -n 2p "$T/card.slack" | cut -d"|" -f1-3)" = "update|DOWN|60.1" ] &&
  sed -n 2p "$T/card.slack" | cut -d"|" -f4- | jq -e ".[2].text.text | contains(\"*Risk: MEDIUM*\")" >/dev/null &&
  [ "$(sed -n 3p "$T/card.slack")" = "post|DOWN|60.1|*Review done* · I found another concern. <https://github.com/example/demo/pull/5>|" ] &&
  [ "$(RDM rdh dm_card_ts)" = 60.1 ] && [ "$(wc -l < "$T/card.slack" | tr -d " ")" = 3 ]'
CARDLIB "handle_status_line rdh '18 note: That case is covered.'"
check "a follow-up note stays a plain reply in the private thread" '
  [ "$(tail -n 1 "$T/card.slack")" = "post|DOWN|60.1|*Review follow-up* · That case is covered. <https://github.com/example/demo/pull/5>|" ] &&
  [ "$(RDM rdh dm_card_ts)" = 60.1 ] && ! grep -q "^post|CREV|" "$T/card.slack"'
CARDLIB "slack_post() { return 1; }; handle_status_line rdh '19 done: The other case is covered too.'"
CARDLIB "slack_dm_retry rdh"
check "retrying a repeated done still sends a plain reply" '
  [ "$(tail -n 1 "$T/card.slack")" = "post|DOWN|60.1|*Review done* · The other case is covered too. <https://github.com/example/demo/pull/5>|" ] &&
  [ -z "$(RDM rdh dm_pending)" ] && [ "$(RDM rdh dm_card_ts)" = 60.1 ] && ! grep -q "^post|CREV|" "$T/card.slack"'
: > "$T/card.slack"
CARDLIB "handle_status_line rdh '20 answer: Is it covered? Yes, in the retry test.'"
check "a quiet review's answer after done goes only to its DM thread and the supervisor" '
  [ "$(cat "$T/card.slack")" = "post|DOWN|60.1|*Review answer* · Is it covered? Yes, in the retry test. <https://github.com/example/demo/pull/5>|" ] &&
  [ "$(RDM rdh state)" = done ] && [ "$(RDM rdh review_done)" = 1 ] &&
  grep -rqF "[rdh] answer: Is it covered? Yes, in the retry test. [quiet:" "$MINION_HOME/supervisor/inbox"'

RDMETA rdg 'slack_channel=D3
slack_ts=8.1
'; FINDINGS rdg 1
: > "$T/card.slack"; CARDLIB "handle_status_line rdg '20 $RDQ'"
check "a review whose thread is the DM gets its card there, in place of the plain line" '[ "$(cut -d"|" -f1-3 "$T/card.slack")" = "post|D3|8.1" ] && CARD 1 | jq -e "any(.[]; .block_id == \"answer\")" >/dev/null && [ -z "$(RDM rdg slack_dm_ts)" ] && [ "$(RDM rdg dm_card_ts)" = 60.1 ]'
cp "$MINION_HOME/tasks/rdg/dm_card.json" "$T/open-card.json"
cp "$MINION_HOME/tasks/rdg/meta" "$T/open-meta"
jq '.posted = []' "$T/rdtask/rdg/findings.json" > "$T/no-posts.json"
mv "$T/no-posts.json" "$T/rdtask/rdg/findings.json"
check "even a done card keeps the decision controls while the finding is unanswered" '
  LIB slack_dm_card rdg done | jq -e "any(.[]; .block_id == \"answer\") and
    any(.[]; .text.text? == \"*Your call (1)*\") and (.[2].text.text | endswith(\"Nothing posted yet\"))" >/dev/null'
# Capture the Slack API payloads using the real post and update functions.
ANSWERAPI() { DM="$T/answer.jsonl" LIB eval '
  SLACK_ENABLED=1
  slack_api() { jq -c --arg method "$1" ". + {method: \$method}" <<< "$2" >> "$DM"; echo "{\"ts\":\"61.1\"}"; }
  '"$1"; }
ANSWERAPI "handle_status_line rdg '21 answer: Is it required? No: older records may omit it.';
           handle_status_line rdg '22 answer: What about new records? Yes, they have it.'"
check "two answers make exactly two plain Slack replies in the existing thread" '
  jq -se '"'"'[.[] | [.method,.channel,.thread_ts,.text,has("blocks")]] == [
    ["chat.postMessage","D3","8.1","*Review answer* · Is it required? No: older records may omit it. <https://github.com/example/demo/pull/5>",false],
    ["chat.postMessage","D3","8.1","*Review answer* · What about new records? Yes, they have it. <https://github.com/example/demo/pull/5>",false]]'"'"' "$T/answer.jsonl" >/dev/null &&
  grep -rqF "[rdg] answer: Is it required? No: older records may omit it." "$MINION_HOME/supervisor/inbox" &&
  cmp -s "$T/open-card.json" "$MINION_HOME/tasks/rdg/dm_card.json" &&
  cmp -s "$T/open-meta" "$MINION_HOME/tasks/rdg/meta"'
: > "$T/answer.jsonl"
ANSWERAPI "handle_status_line rdg '23 done: Is it required? No, it is optional.'"
check "a legacy done is a plain answer and leaves the open decision and card in place" '
  jq -se '"'"'length == 1 and (.[0] | .method == "chat.postMessage" and .channel == "D3" and .thread_ts == "8.1" and
    .text == "*Review answer* · Is it required? No, it is optional. <https://github.com/example/demo/pull/5>" and (has("blocks") | not))'"'"' "$T/answer.jsonl" >/dev/null &&
  [ "$(RDM rdg state)" = needs-decision ] && [ "$(RDM rdg dm_seq)" = 1 ] &&
  [ -z "$(RDM rdg decided_1)" ] && [ -z "$(RDM rdg review_done)" ] &&
  cmp -s "$T/open-card.json" "$MINION_HOME/tasks/rdg/dm_card.json"'
FINDINGS rdg 1
CARDLIB "meta_set rdg decided_1 'slack-dm|20|10:00|post: 3'"
CARDLIB "handle_status_line rdg '21 done: Posted one comment.'"
rdg_card=$(RDM rdg dm_card_ts)
check "the first done after a decision still posts a result card" '
  [ "$rdg_card" = 60.3 ] && CARD 3 | jq -e "all(.[]; .type != \"actions\") and (.[2].text.text | contains(\"Posted 1 comment(s)\"))" >/dev/null'
: > "$T/card.slack"
CARDLIB "handle_status_line rdg '22 working: new message after done'; handle_status_line rdg '23 done: The retry stops at three attempts.'"
check "a follow-up after returning to working replies in the bound DM and edits only the existing result card" '
  [ "$(sed -n 1p "$T/card.slack" | cut -d"|" -f1-3)" = "update|D3|$rdg_card" ] &&
  [ "$(sed -n 2p "$T/card.slack")" = "post|D3|8.1|*rdg* · done: The retry stops at three attempts. <https://github.com/example/demo/pull/5>|" ] &&
  [ "$(RDM rdg dm_card_ts)" = "$rdg_card" ] && [ "$(wc -l < "$T/card.slack" | tr -d " ")" = 2 ]'
check "the review brief has the worker write findings.json before each decision or result" 'B=$ROOT/templates/dod-review.md; grep -q "^# Write findings.json" "$B" && grep -q "Before every .needs-decision:. or .done:. report" "$B" && grep -q "\"action\": \"{{REVIEW_ACTION}}\"" "$B"'
check "the review brief uses self-contained answers before or after a result and preserves pending decisions" '
  B=$ROOT/templates/dod-review.md
  grep -F "before or after the review result and whether or not a decision is pending" "$B" |
    grep -F "answer: <the answer>" | grep -F "brief quote or restatement" |
    grep -F "self-contained" | grep -qF "Leave the earlier result and any pending decisions as they are" &&
  ! grep -q "put the answer itself in your .done:" "$B"'
# Automatic GitHub approval runs in the watcher and uses the same private result delivery.
APPROVAL_HEAD=0123456789012345678901234567890123456789
APPROVAL_PR=https://github.com/example/demo/pull/5
export APPROVAL_FIXTURE="$ROOT/tests/data/review-approval.json" APPROVAL_LOG="$T/approval.log"
mkdir -p "$T/ghbin"
cat > "$T/ghbin/gh" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "api --hostname github.com graphql "*)
    echo read >> "$APPROVAL_LOG"
    cat "$APPROVAL_FIXTURE" ;;
  "api --hostname github.com repos/example/demo/pulls/5/reviews --method POST --input -")
    payload=$(cat)
    printf '%s\n' "$payload" >> "$APPROVAL_LOG"
    jq -c '{state: "APPROVED", commit_id, html_url: "https://github.com/example/demo/pull/5#pullrequestreview-42"}' <<< "$payload" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$T/ghbin/gh"
"$M" project add eligible https://github.com/example/demo.git - - review-auto-approve=true >/dev/null
"$M" project add ineligible https://github.com/example/demo.git - - review-auto-approve=false >/dev/null
AAMETA() {  # <id> <project> <task opt-in flag>
  RDMETA "$1" "project=$2
review_auto_approve=$3
review_head=$APPROVAL_HEAD
slack_channel=CREV
slack_ts=8.1
slack_dm_ts=60.9
"
  echo "Completed review" > "$T/rdtask/$1/report.md"
  jq -n --arg pr "$APPROVAL_PR" --arg h "$APPROVAL_HEAD" \
    '{pr: $pr, head: $h, risk: "LOW", findings: [], posted: []}' > "$T/rdtask/$1/findings.json"
}
AAMETA aa-off eligible false
AAMETA aa-revoked ineligible true
AAMETA aa-legacy eligible true
jq '.head = "0123456"' "$T/rdtask/aa-legacy/findings.json" > "$T/aaf" && mv "$T/aaf" "$T/rdtask/aa-legacy/findings.json"
AAMETA aa-blocker eligible true
jq '.findings = [{n: 1, sev: "MEDIUM", action: "already_raised", raised_by: "dev"}]' \
  "$T/rdtask/aa-blocker/findings.json" > "$T/aaf" && mv "$T/aaf" "$T/rdtask/aa-blocker/findings.json"
AAMETA aa-decision eligible true
AAMETA aa-unnumbered eligible true
AAMETA aa-unfinished eligible true
rm "$T/rdtask/aa-unfinished/report.md"
AAMETA aa-superseded eligible true
AAMETA aa-risk eligible true
jq '.risk = "MEDIUM"' "$T/rdtask/aa-risk/findings.json" > "$T/aaf" && mv "$T/aaf" "$T/rdtask/aa-risk/findings.json"
: > "$T/card.slack"
CARDLIB 'for id in aa-off aa-revoked aa-legacy aa-blocker aa-unfinished aa-risk; do handle_status_line "$id" "1 done: review complete"; done
         handle_status_line aa-superseded "1 done: review complete" 0
         handle_status_line aa-decision "1 needs-decision: review of PR: user decision pending"
         handle_status_line aa-decision "2 done: early completion"
         handle_status_line aa-unnumbered "1 needs-decision: a user decision is pending"
         handle_status_line aa-unnumbered "2 working: review resumed"
         handle_status_line aa-unnumbered "3 done: review complete"'
check "off, revoked, unverified, higher-risk and blocked reviews never reach GitHub" '
  [ ! -e "$APPROVAL_LOG" ] &&
  [ -z "$(RDM aa-off review_approval)" ] &&
  RDM aa-revoked review_approval | grep -q "no longer opted in" &&
  RDM aa-legacy review_approval | grep -q "findings could not be verified" &&
  RDM aa-blocker review_approval | grep -q "blocking findings" &&
  RDM aa-unfinished review_approval | grep -q "findings could not be verified" &&
  RDM aa-superseded review_approval | grep -q "newer review update" &&
  RDM aa-risk review_approval | grep -q "review risk was above LOW" &&
  RDM aa-unnumbered review_approval | grep -q "needed a user decision" &&
  [ -z "$(RDM aa-decision review_done)" ]'
CARDLIB 'meta_set aa-decision decided_1 "cli|2|10:00|post: none"; handle_status_line aa-decision "3 done: nothing more posted"'
check "answering an escalation still keeps approval manual" '
  RDM aa-decision review_approval | grep -q "needed a user decision" && [ ! -e "$APPROVAL_LOG" ]'
AAMETA aa-ok eligible true
: > "$T/card.slack"
CARDLIB 'handle_status_line aa-ok "1 done: review complete"'
check "an eligible review posts one attributed, commit-bound approval and links it only in the review DM" '
  [ "$(grep -c ^read$ "$APPROVAL_LOG")" = 1 ] &&
  tail -n 1 "$APPROVAL_LOG" | jq -e --arg h "$APPROVAL_HEAD" \
    ".event == \"APPROVE\" and .commit_id == \$h and (.body | contains(\"on behalf of review-owner\"))" >/dev/null &&
  grep -q "^post|DOWN|60.9|.*GitHub approval submitted" "$T/card.slack" &&
  ! grep -q "^post|CREV|" "$T/card.slack" &&
  grep -Fq "<$APPROVAL_PR#pullrequestreview-42|View approval>" "$T/card.slack"'
CARDLIB 'handle_status_line aa-ok "1 done: review complete"'
check "a repeated completion does not submit an approval again" '[ "$(wc -l < "$APPROVAL_LOG" | tr -d " ")" = 2 ]'

# A quiet review's result line: proposed in the DM with buttons, posted to the shared thread once
LINELIB() { DM="$T/line.slack" LIB eval "SLACK_ENABLED=1; SLACK_BOT_TOKEN=x; slack_post() { n=\$(( \$(cat \"\$DM\" 2>/dev/null | wc -l) + 1 )); printf 'post|%s|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" \"\${4:-}\" >> \"\$DM\"; echo 70.\$n; }; slack_update() { printf 'update|%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" >> \"\$DM\"; }; $1"; }
RDMETA rdl 'slack_channel=CREV
slack_ts=8.1
slack_dm_ts=50.9
'
LINE="Risk LOW; posted 1 comment (https://github.com/example/demo/pull/5#pullrequestreview-1). #2 HIGH db/m.py:12 drops the index, already raised by dev2."
: > "$T/line.slack"; LINELIB "cmd_slack propose-line rdl '$LINE' > \"\$DM.out\""
check "propose-line stores the line and shows it in the review's DM thread with Post to thread / Don't post" '[ "$(RDM rdl thread_line)" = "$LINE" ] && [ "$(cut -d"|" -f1-3 "$T/line.slack")" = "post|DOWN|50.9" ] && cut -d"|" -f5- "$T/line.slack" | jq -e "([.[1].elements[] | [.action_id, .value]] == [[\"minion_line_post\", \"rdl\"], [\"minion_line_skip\", \"rdl\"]]) and (.[0].text.text | contains(\"<https://slack.com/archives/CREV/p81|the thread in <#CREV>>\") and contains(\">$LINE\"))" >/dev/null && [ "$(RDM rdl thread_line_ts)" = 70.1 ] && grep -q "Post to thread / Don.t post" "$T/line.slack.out"'
check "... and nothing goes to the shared thread yet" '! grep -q "^post|CREV|" "$T/line.slack"'
: > "$T/line.slack"; LINELIB "( MINION_FROM=slack-dm cmd_slack post-line rdl >/dev/null )"
check "Post to thread posts it once in the shared thread, tells the supervisor and settles the proposal" '[ "$(sed -n 1p "$T/line.slack")" = "post|CREV|8.1|$LINE|" ] && [ "$(sed -n 2p "$T/line.slack")" = "update|DOWN|70.1|Posted to the shared thread: $LINE" ] && RDM rdl thread_line_done | grep -q "^posted|slack-dm|" && grep -rqF "[rdl] result line posted to the shared Slack thread (from slack-dm): $LINE" "$MINION_HOME/supervisor/inbox"'
: > "$T/line.slack"; LINELIB "( cmd_slack post-line rdl --text 'again' ) 2>\"\$DM.err\"; echo \$? > \"\$DM.rc\"; ( cmd_slack skip-line rdl ) 2>>\"\$DM.err\"; echo \$? >> \"\$DM.rc\""
check "a second post, or Don't post after it, is refused with exit 3 and posts nothing" '[ "$(cat "$T/line.slack.rc" | tr "\n" " ")" = "3 3 " ] && [ ! -s "$T/line.slack" ] && grep -q "^already posted from slack-dm at" "$T/line.slack.err"'
RDMETA rdm 'slack_channel=CREV
slack_ts=8.2
archived=1
'
: > "$T/line.slack"; LINELIB "cmd_slack propose-line rdm 'Risk LOW; no concerns found.' >/dev/null; ( MINION_FROM=slack-dm cmd_slack post-line rdm --text 'Risk LOW, nothing to add.' >/dev/null )"
check "the owner's own wording (a thread: reply) is posted instead, even after the review was cleaned up" 'grep -qx "post|CREV|8.2|Risk LOW, nothing to add.|" "$T/line.slack" && RDM rdm thread_line_done | grep -q "^posted|"'
RDMETA rdn 'slack_channel=CREV
slack_ts=8.3
'
: > "$T/line.slack"; LINELIB "cmd_slack propose-line rdn 'x' >/dev/null; ( MINION_FROM=slack-dm cmd_slack skip-line rdn >/dev/null ); ( cmd_slack post-line rdn ) 2>/dev/null; echo \$? > \"\$DM.rc\""
check "Don't post records it, and a later post is refused" 'RDM rdn thread_line_done | grep -q "^skipped|slack-dm|" && [ "$(cat "$T/line.slack.rc")" = 3 ] && ! grep -q "^post|CREV|8.3" "$T/line.slack" && grep -q "^update|DOWN|.*|Not posted to the shared thread.$" "$T/line.slack"'
check "propose-line is only for a review in a shared thread" '! LINELIB "cmd_slack propose-line rd3 x" 2>/dev/null && ! LINELIB "cmd_slack propose-line rd2 x" 2>/dev/null'
check "the supervisor contract proposes the result line, and posts it only on approval, once" 'A=$MINION_HOME/supervisor/AGENTS.md; grep -q "minion slack propose-line <id> \"<line>\"" "$A" && grep -q "minion slack post-line <id>" "$A" && grep -q "minion slack skip-line <id>" "$A" && ! grep -q "post it with .minion slack reply" "$A"'
rm -f "$MINION_HOME/state/slack.dm"

finish
