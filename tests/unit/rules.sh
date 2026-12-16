#!/usr/bin/env bash
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
# These tests call library functions. They never start minion or tmux.
for lib in common watch slack prune; do . "$ROOT/lib/$lib.sh"; done

failures=0
expect() {  # <name> <expected text> <actual text>
  if [ "$2" = "$3" ]; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s\n  wanted: <%s>\n     got: <%s>\n' "$1" "$2" "$3"
    failures=$((failures + 1))
  fi
}

expect_status() {
  local STATUS_STATE STATUS_MESSAGE
  if parse_status_line "$1"; then
    expect "$2" "$3" "$STATUS_STATE|$STATUS_MESSAGE"
  else
    expect "$2" "$3" ignored
  fi
}

expect_status '42 needs-decision: review: choose #2' 'status preserves colons in report text' 'needs-decision|review: choose #2'
expect_status '42 ready : PR waiting' 'status permits spaces before the separator' 'ready|PR waiting'
expect_status '42 answer: Always present? No: older records can omit it.' 'status recognizes an answer' 'answer|Always present? No: older records can omit it.'
expect_status '42 watcher: something happened' 'unknown status is a note' 'note|something happened'
expect_status '42 text without a separator' 'status ignores a line without a separator' ignored

guard_result() {
  local err rc=0
  err=$( (decide_guard review "$@") 2>&1) || rc=$?
  printf '%s|%s' "$rc" "$err"
}
EXPECT_PREV='slack-dm|100|10:15|post: 2 | revised'
expect 'current unanswered question accepts a decision' '0|' "$(guard_result 3 3 '' needs-decision)"
expect 'chat without a sequence uses the current question' '0|' "$(guard_result '' 3 '' needs-decision)"
expect 'an old card is rejected before considering a previous answer' \
  '1|minion: that question is out of date: review has asked a newer one since' "$(guard_result 2 3 "$EXPECT_PREV" needs-decision)"
expect 'first answer still wins after the state changes and retains pipes in the answer' \
  '3|already answered from slack-dm at 10:15: post: 2 | revised' "$(guard_result 3 3 "$EXPECT_PREV" done)"
expect 'an unanswered task must be waiting for a decision' \
  '1|minion: review is not waiting for a decision (it is working)' "$(guard_result '' 3 '' working)"
expect 'a capitalized post answer can have leading whitespace' 'yes' "$(is_post_answer $'\tPOST: 2' && echo yes)"
expect 'discussion does not count as a post answer' '2' "$(is_post_answer 'why #2?' || echo 2)"

value=$'=minion-px: spaced "text" with \'apostrophe\', \\ and\nnewline\t☁'
expect 'rq uses POSIX single quotes for an exact tmux target' "'=minion-px:'" "$(rq '=minion-px:')"
expect 'rq encodes an empty argument' "''" "$(rq '')"
expect 'shq encodes an empty argument' "''" "$(shq '')"
expect 'rq round-trips whitespace, quotes and literal backslashes in sh' "$value" "$(sh -c "printf '%s' $(rq "$value")")"
expect 'shq round-trips whitespace, quotes and literal backslashes in Bash' "$value" "$(bash -c "printf '%s' $(shq "$value")")"

evidence() {
  local VERDICT=finish REASON="worker reported $2"
  check_finished_evidence "$@"
  printf '%s|%s' "$VERDICT" "$REASON"
}
expect 'active worker turn prevents cleanup' 'keep|worker reported done, but a turn is still running' "$(evidence ship done running 0)"
expect 'taken-over worker prevents cleanup' 'keep|worker reported done, but a turn is still running' "$(evidence ship done interactive 0)"
expect 'edit hold prevents cleanup' 'keep|worker reported done, but it is on hold for minion edit' "$(evidence ship done editing 0)"
expect 'finished review needs a report' 'keep|reported done but wrote no report' "$(evidence review done idle 0)"
expect 'review that failed needs no report' 'finish|worker reported failed' "$(evidence review failed idle 0)"
expect 'finished research stays open' 'kept|worker reported done' "$(evidence research done idle 1)"
expect 'finished research can be included explicitly' 'finish|worker reported done' "$(PRUNE_RESEARCH=1 evidence research done idle 1)"

# The PR aggregate reads through these functions in production. Use fixed
# results to test the ordering, independently of GitHub and the task record.
pr_count() { echo 3; }
task_prs() { printf '1 fixture-1\n2 fixture-2\n3 fixture-3\n'; }
pr_state() { case "$2" in 1) echo "$FIRST" ;; 2) echo "$SECOND" ;; 3) echo "$THIRD" ;; esac; }
expect 'an open PR takes precedence over unknown or merged' OPEN "$(FIRST=MERGED SECOND= THIRD=OPEN task_pr_state ship)"
expect 'an unknown PR keeps the aggregate unknown' '' "$(FIRST=MERGED SECOND= THIRD=CLOSED task_pr_state ship)"
expect 'all finished PRs with one merge count as merged' MERGED "$(FIRST=CLOSED SECOND=MERGED THIRD=FOREIGN task_pr_state ship)"
expect 'all closed or foreign PRs count as closed' CLOSED "$(FIRST=CLOSED SECOND=FOREIGN THIRD=CLOSED task_pr_state ship)"

pr_json='{"state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","reviewDecision":"APPROVED","headRefOid":"123456789","headRefName":"minion/ship","baseRefName":"main","comments":[{}],"reviews":[{},{}]}'
summary() {
  jq -c --argjson check "$1" '.statusCheckRollup = $check' <<< "$pr_json" | format_pr_summary
}
expect 'a green approved PR can be merged' \
  'OPEN|false|MERGEABLE|-|0|APPROVED|1|2|123456789|minion/ship|main|1' \
  "$(summary '[{"conclusion":"NEUTRAL","status":"COMPLETED"}]' | cut -d'|' -f1-12)"
expect 'PR checks deduplicate failure names and count both pending APIs' \
  'OPEN|false|MERGEABLE|lint/format,test|1|APPROVED|1|2|123456789|minion/ship|main|0|checks: 0 ok, 2 failing (lint/format, test), 2 pending; review=APPROVED; comments=1 reviews=2; head=12345678' \
  "$(summary '[{"name":"test","conclusion":"FAILURE"},{"context":"lint|format","state":"ERROR"},{"name":"test","conclusion":"FAILURE"},{"name":"build","status":"IN_PROGRESS"},{"context":"legacy","state":"PENDING"}]')"
expect 'an approved green draft still cannot be merged' 0 \
  "$(jq -c '.isDraft = true' <<< "$pr_json" | format_pr_summary | cut -d'|' -f12)"

meta_get() {
  case "$1:$2" in
    ship:pr) echo https://github.com/example/demo/pull/7 ;;
    review:review_pr) echo https://github.com/example/demo/pull/8 ;;
    *) return 1 ;;
  esac
}
expect 'Slack status includes a ship PR when missing from the line' '*ship* · paused: waiting <https://github.com/example/demo/pull/7>' "$(slack_status_text ship paused waiting)"
expect 'Slack status omits a duplicate PR link' '*ship* · ready: https://github.com/example/demo/pull/7' "$(slack_status_text ship ready https://github.com/example/demo/pull/7)"
expect 'Slack status falls back to the PR under review' '*review* · done: posted <https://github.com/example/demo/pull/8>' "$(slack_status_text review done posted)"
expect 'Slack status does not add an empty link' '*research* · done: found it' "$(slack_status_text research done 'found it')"
expect 'Slack review message labels a pending decision' '*Review needs your call* · choose <https://github.com/example/demo/pull/8>' "$(slack_dm_text review needs-decision choose)"

[ "$failures" = 0 ]
