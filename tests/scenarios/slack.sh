#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

fake_gh
U=https://github.com/example/demo/pull
mkdir -p "$MINION_HOME/tasks/"{ms1,rv1,t1,bs1} "$T/mstask/inbox"
git clone -q "$T/origin.git" "$T/mswt"
printf 'id=ms1\nkind=ship\nproject=demo\nhost=local\nmode=headless\nstate=merged\ntask_dir=%s\n' "$T/mstask" > "$MINION_HOME/tasks/ms1/meta"
printf 'id=rv1\nkind=review\nreview_pr=%s/7\n' "$U" > "$MINION_HOME/tasks/rv1/meta"
printf 'id=t1\nkind=ship\n' > "$MINION_HOME/tasks/t1/meta"
printf 'id=bs1\nkind=ship\npr=%s/9\n' "$U" > "$MINION_HOME/tasks/bs1/meta"
LIB handle_status_line ms1 "4 pr: $U/34"

# The Slack mirror: one post per forwarded status line, naming the task and linking its PR
check "a Slack post names the task and links its PR" '[ "$(LIB slack_status_text ms1 paused "waiting for the checks")" = "*ms1* · paused: waiting for the checks <$U/34>" ]'
check "... without repeating a PR link the line already has" '[ "$(LIB slack_status_text ms1 ready "$U/34")" = "*ms1* · ready: $U/34" ]'
check "... a review links the PR it reviews" '[ "$(LIB slack_status_text rv1 done "risk LOW; nothing posted")" = "*rv1* · done: risk LOW; nothing posted <$(sed -n "s/^review_pr=//p" "$MINION_HOME/tasks/rv1/meta")>" ]'
check "... and a task without a PR gets no link" '[ "$(LIB slack_status_text t1 done "the answer is 42")" = "*t1* · done: the answer is 42" ]'
printf 'slack_channel=C1\nslack_ts=111.2\n' >> "$MINION_HOME/tasks/ms1/meta"
MIRROR="$T/mirror.slack" LIB eval 'SLACK_ENABLED=1; slack_post() { printf "%s|%s|%s\n" "$1" "$2" "$3" >> "$MIRROR"; }; handle_status_line ms1 "5 working: busy"; handle_status_line ms1 "6 blocked: GitHub is not signed in here"'
check "the watcher mirrors each non-working status line as one Slack post in the task's thread" '[ "$(wc -l < "$T/mirror.slack" | tr -d " ")" = 1 ] && [ "$(cat "$T/mirror.slack")" = "C1|111.2|*ms1* · blocked: GitHub is not signed in here <$U/34>" ]'
MIRROR="$T/mirror.slack" LIB eval 'SLACK_ENABLED=1; slack_post() { printf "%s|%s|%s\n" "$1" "$2" "$3" >> "$MIRROR"; }; handle_status_line ms1 "7 answer: The checks are still running."'
check "a non-review answer uses the ordinary note mirror and keeps the state" '[ "$(tail -n 1 "$T/mirror.slack")" = "C1|111.2|*ms1* · note: The checks are still running. <$U/34>" ] && [ "$(HS ms1)" = blocked ]'
# A review bound to a shared channel's thread is quiet there: its lines go to the supervisor only,
# tagged; in the user's DM it is mirrored as before, like ship and research tasks everywhere.
mkdir -p "$MINION_HOME/tasks/rq1" "$MINION_HOME/tasks/rq2"
printf 'id=rq1\nkind=review\nproject=demo\nhost=local\nreview_pr=https://github.com/example/demo/pull/5\nstate=working\nslack_channel=CREV\nslack_ts=8.1\ncreated=1\n' > "$MINION_HOME/tasks/rq1/meta"
sed 's/rq1/rq2/; s/^slack_channel=.*/slack_channel=D3/' "$MINION_HOME/tasks/rq1/meta" > "$MINION_HOME/tasks/rq2/meta"
RQ="needs-decision: review of https://github.com/example/demo/pull/5: risk MEDIUM; posted 0 comment(s). Your call: #1 LOW api/x.py:40 retries forever. Already raised by others: #2 HIGH db/m.py:12 drops the index (already raised by alice). Reply in this thread \"post: 1\" or \"post: none\"."
MIRROR="$T/quiet.slack" RQ="$RQ" LIB eval 'SLACK_ENABLED=1; slack_post() { printf "%s|%s|%s\n" "$1" "$2" "$3" >> "$MIRROR"; }; handle_status_line rq1 "7 $RQ"; meta_set rq1 decided_1 "cli|7|10:00|post: none"; handle_status_line rq1 "8 done: nothing more posted"; handle_status_line rq2 "9 $RQ"'
check "a review in a shared channel's thread posts none of its status lines there" '! grep -q "^CREV|" "$T/quiet.slack"'
check "... they reach the supervisor, tagged as not posted" 'grep -rqF "[rq1] $RQ [quiet: not posted to the shared Slack thread CREV:8.1]" "$MINION_HOME/supervisor/inbox" && grep -rqF "[rq1] done: nothing more posted [quiet: not posted" "$MINION_HOME/supervisor/inbox"'
check "... while a review in the user's DM is mirrored there as written" '[ "$(cat "$T/quiet.slack")" = "D3|8.1|*rq2* · $RQ" ]'
check "the review brief's decision line stands on its own: findings, ones already raised, how to answer, no commands" 'B=$ROOT/templates/review-result-decision.md; grep -q "Your call: #<n> <SEV> <file:line>: <what goes wrong>" "$B" && grep -q "Already raised by others: #<n> <SEV> <file:line>: <what goes wrong> (already raised by <login>)" "$B" && grep -q "Reply in this thread \"post: 1,3\"" "$B" && ! grep -q "(minion report" "$B"'
check "the supervisor contract keeps reviews in shared threads quiet and posts a result only once the user approves" 'A=$MINION_HOME/supervisor/AGENTS.md; grep -q "^## Reviews in shared Slack threads are quiet" "$A" && grep -q "only after they approve it" "$A" && grep -q "already raised by <login>" "$A"'

# A merge reaches Slack as one post from minion, whatever merged it: which PR, what the
# task was, and whether PRs remain or the task is closed. The watcher's "merged" line and
# the worker's "done" after the final post still reach the supervisor, but not Slack.
mkdir -p "$T/sftask/inbox/handled" "$MINION_HOME/tasks/sf1"
printf 'id=sf1\nkind=ship\nproject=demo\nhost=local\nmode=headless\nbranch=minion/sf1\nbase=main\nworktree=%s\ntask_dir=%s\nstate=working\nsummary=Paint the button blue.\nslack_channel=C7\nslack_ts=7.1\ncreated=1\n' "$T/mswt" "$T/sftask" > "$MINION_HOME/tasks/sf1/meta"
SL() { MIRROR="$T/final.slack" LIB eval "SLACK_ENABLED=1; slack_post() { printf '%s|%s|%s\n' \"\$1\" \"\$2\" \"\$3\" >> \"\$MIRROR\"; }; $1"; }
SL "handle_status_line sf1 '1 pr: $U/71 (part 1 of 3)'; handle_status_line sf1 '2 pr: $U/72 (part 2 of 3)'"
PRF 71 OPEN minion/sf1 main; PRF 72 OPEN minion/sf1.2 main; SL 'babysit_task sf1'
PRF 71 MERGED minion/sf1 main; SL 'babysit_task sf1'
check "a merge with PRs remaining posts which PR merged and what remains" '[ "$(sed -n 3p "$T/final.slack")" = "C7|7.1|*sf1*: PR #71 merged (Paint the button blue.); 1 more PR still open, and 1 more PR still to open. <$U/71>" ]'
check "... and no separate merged line in Slack, while the supervisor still gets it" '[ "$(wc -l < "$T/final.slack" | tr -d " ")" = 3 ] && grep -rq "^\[sf1\] merged: PR 1 ($U/71) was merged" "$MINION_HOME/supervisor/inbox"'
SL "handle_status_line sf1 '3 pr: $U/73 (part 3 of 3)'"; PRF 73 OPEN minion/sf1.3 main
PRF 72 MERGED minion/sf1.2 main; SL 'babysit_task sf1'
check "... the last open PR merging with one still to open says so, not task closed" '[ "$(sed -n 5p "$T/final.slack")" = "C7|7.1|*sf1*: PR #72 merged (Paint the button blue.); 1 more PR still open. <$U/72>" ]'
PRF 73 MERGED minion/sf1.3 main; SL 'babysit_task sf1'
check "the merge that finishes the task posts one final message: PR, summary, task closed, full URL" '[ "$(sed -n 6p "$T/final.slack")" = "C7|7.1|*sf1* finished: PR #73 merged (Paint the button blue.). Task closed. <$U/73>" ] && [ "$(sed -n "s/^state=//p" "$MINION_HOME/tasks/sf1/meta")" = merged ]'
SL "handle_status_line sf1 '4 done: merged $U/73'"
check "the worker's done after it goes to the supervisor only" '[ "$(wc -l < "$T/final.slack" | tr -d " ")" = 6 ] && grep -rq "^\[sf1\] done: merged $U/73" "$MINION_HOME/supervisor/inbox"'
check "the final message names a single-PR task's PR the same way" '[ "$(LIB slack_merged_text bs1 1 1)" = "*bs1* finished: PR #9 merged. Task closed. <https://github.com/example/demo/pull/9>" ]'

# Slack inbound routing (slack/bridge.py, offline): DMs count in full; elsewhere only @mentions, once
BR() { python3 -I "$ROOT/tests/bridge.py" "$@"; }
# The bridge's watchdog (fake client and clock) and the session's restart loop
check "the Slack bridge's watchdog checks quietly while connected" 'BR watchdog-steady watchdog-health-merges'
check "... reconnects with backoff after a drop, logging and recording both" 'BR watchdog-reconnects'
check "... reconnects after the machine slept, even when the socket looks open" 'BR watchdog-wake watchdog-wake-fails'
check "... gives up and exits non-zero after minutes without a connection" 'BR watchdog-gives-up'
mkdir -p "$T/fakebr/slack"
printf 'import os, sys\nf = os.path.join(os.path.dirname(sys.argv[0]), "n")\nn = int(open(f).read()) + 1 if os.path.exists(f) else 1\nopen(f, "w").write(str(n))\nsys.exit(3 if n < 3 else 0)\n' > "$T/fakebr/slack/bridge.py"
BRLOOP=$(MINION_HOME="$T/fakebr/home" MINION_ROOT="$ROOT" bash -c '. "$MINION_ROOT/lib/common.sh"; . "$MINION_ROOT/lib/slack.sh"; mkdir -p "$STATE_DIR"; MINION_ROOT=$1 SLACK_PYTHON=python3 SLACK_RESTART_SECS=0 slack_bridge_loop' _ "$T/fakebr")
check "the Slack session runs the bridge again each time it exits non-zero" 'bash -c "${BRLOOP%; exec bash -l}" >/dev/null && [ "$(cat "$T/fakebr/slack/n")" = 3 ] && [ "$(grep -c "bridge exited (3); restarting in 0s" "$T/fakebr/home/state/slack.log")" = 2 ]'
check "the Slack bridge handles every owner DM: top level and threads to the supervisor" 'BR dm-top dm-thread-unbound'
check "... a DM in a worker's thread steers it, and sup reaches the supervisor" 'BR dm-bound dm-bound-sup dm-mention-ignored-as-app-mention'
check "outside DMs, a reply in a worker's thread without a mention is ignored" 'BR bound-no-mention private-bound-no-mention mpim-no-mention channel-no-mention'
check "... a mention in a worker's thread steers it exactly once, mention stripped" 'BR bound-mention-once bound-mention-sup'
check "... a mention elsewhere reaches the supervisor exactly once" 'BR channel-mention-once mpim-mention'
check "... others, bots, edits and a bare mention are ignored" 'BR others-ignored bots-and-edits-ignored bare-mention-ignored'
check "the owner's flag reaction (default :warning:) on a bot message flags it to the supervisor with its task (thread or root) or -" 'BR flag-thread-reply flag-thread-root flag-unbound reaction-not-routed'
check "... a flag on a cleaned-up task's message names it as closed, while replies there still never reach it" 'BR flag-closed-task flag-live-task flag-prefers-live closed-not-steered'
check "... once per message; other reactions, users, removals and non-bot messages are ignored" 'BR flag-once flag-ignored'
check "in a review channel, anyone's @mention reaches the supervisor once as a review request" 'BR review-top review-message-event-ignored review-channels-parsed'
check "... a reply carries the thread root's text, so a PR link posted there is seen" 'BR review-reply-has-root review-bare-mention-reply'
check "... flattened to one bounded line" 'BR review-one-line review-capped'
check "... and nothing else from others counts: other channels, DMs, plain messages, worker threads, bots" 'BR review-other-channel-ignored review-dm-ignored review-no-mention-ignored review-bound-thread-ignored review-bots-ignored review-bare-mention-top-ignored review-off-when-unset'
check "... while the owner's messages there are handled as before" 'BR review-owner-unchanged'
POSTS="$T/thread.slack" LIB eval '. "$MINION_ROOT/lib/slack.sh"; SLACK_ENABLED=1; SLACK_BOT_TOKEN=x; slack_post() { printf "%s|%s|%s\n" "$1" "$2" "$3" >> "$POSTS"; }; cmd_slack thread ms1 D9:5.5 >/dev/null; cmd_slack thread ms1 C1:111.2 >/dev/null; cmd_slack thread rq1 CREV:8.1 >/dev/null; cmd_slack thread rq2 D3:8.1 >/dev/null'
check "binding a worker to a DM thread says replies there go to the worker" 'sed -n 1p "$T/thread.slack" | grep -q "^D9|5.5|Started \*ms1\*.*replies here go to the worker (start with .sup . to reach the supervisor)"'
check "... and in a channel, that a reply must @mention the bot to steer it" 'sed -n 2p "$T/thread.slack" | grep -q "^C1|111.2|.*to steer the worker, reply here and @mention me.*replies without the mention are ignored" && [ "$(sed -n "s/^slack_channel=//p" "$MINION_HOME/tasks/ms1/meta")" = C1 ]'
check "a review bound in a shared channel says only that it started and a result will follow" '[ "$(sed -n 3p "$T/thread.slack")" = "CREV|8.1|Started reviewing https://github.com/example/demo/pull/5. A short result will follow in this thread." ]'
check "... in the user's DM it gets the usual start message" 'sed -n 4p "$T/thread.slack" | grep -q "^D3|8.1|Started \*rq2\* (review, demo).*replies here go to the worker"'
check "the Slack bridge takes a review's post: answer in the user's DM thread straight to the worker" 'BR review-dm-answer'
check "... and a quiet review's shared thread obeys only the owner's @mention" 'BR review-quiet-thread'
check "the Slack bridge sends a review's post: answer through minion decide, from the DM or the shared thread" 'BR review-post-decides review-dm-thread'
check "a review card's Post selected / Post all / Post none buttons answer through minion decide for that card's question" 'BR card-post-selected card-post-all card-post-none'
check "... nothing ticked sends nothing; others' presses, checkboxes and other buttons are not answers" 'BR card-nothing-ticked card-others-ignored'
check "a proposed result line's buttons, and a thread: reply in a review's DM thread, post it through minion (cleaned-up reviews too)" 'BR line-buttons line-thread-reply'

check "... the flag reaction is SLACK_FLAG_EMOJI (colons optional), and only that one counts" 'BR flag-emoji-default flag-emoji-configured flag-emoji-from-env flag-ignored'
check "the config template sets SLACK_FLAG_EMOJI=warning" 'grep -q "^SLACK_FLAG_EMOJI=warning " "$MINION_HOME/config"'

finish
