#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

fake_gh
export PATH="$T/ghbin:$PATH"
enable_web
"$M" up >/dev/null
web_sign_in
mkdir -p "$T/dl"
P() { "$M" prune "$@" 2>&1; }

# review tasks: a project whose URL looks like GitHub but whose checkout's origin is
# the local bare repo, a PR ref in that origin, the stand-in gh, and review skills
# under a throwaway HOME.
git clone -q "$T/origin.git" "$T/rvscratch"
mkdir -p "$T/rvscratch/.claude/skills/rv-proj"; echo "base version" > "$T/rvscratch/.claude/skills/rv-proj/SKILL.md"
git -C "$T/rvscratch" add .claude; git -C "$T/rvscratch" commit -q -m "review skill"; git -C "$T/rvscratch" push -q origin HEAD:main
echo "pr version" > "$T/rvscratch/.claude/skills/rv-proj/SKILL.md"
git -C "$T/rvscratch" commit -q -am "the PR"; git -C "$T/rvscratch" push -q origin HEAD:refs/pull/7/head
PRHEAD=$(git -C "$T/rvscratch" rev-parse HEAD)
git clone -q "$T/origin.git" "$T/rvcheckout"
"$M" project add rvp https://github.com/acme/demo.git - - clone="$T/rvcheckout" >/dev/null
"$M" project add rvq git@github.com:acme/demo.git - - clone="$T/rvcheckout" review=nosuch >/dev/null
jq -n --arg h "$PRHEAD" '{state: "OPEN", baseRefName: "main", headRefOid: $h}' > "$T/pr-7.json"
# PR 8 was merged into main; its refs/pull/8/head stays, as on GitHub. PR 60 was closed unmerged.
git -C "$T/rvscratch" checkout -q -b pr8 origin/main; echo merged > "$T/rvscratch/merged.txt"
git -C "$T/rvscratch" add merged.txt; git -C "$T/rvscratch" commit -q -m "PR 8"
git -C "$T/rvscratch" push -q origin HEAD:refs/pull/8/head HEAD:main
PR8HEAD=$(git -C "$T/rvscratch" rev-parse HEAD)
jq -n --arg h "$PR8HEAD" '{state: "MERGED", baseRefName: "main", headRefOid: $h}' > "$T/pr-8.json"
jq -n '{state: "CLOSED", baseRefName: "main", headRefOid: "0000000000000000000000000000000000000000"}' > "$T/pr-60.json"
mkdir -p "$T/rvhome/.claude/skills/rv-test" "$T/rvhome/.agents/skills"
echo "user review skill" > "$T/rvhome/.claude/skills/rv-test/SKILL.md"; echo "checklist" > "$T/rvhome/.claude/skills/rv-test/checklist.md"
ln -s "$T/rvhome/.claude/skills/rv-test" "$T/rvhome/.agents/skills/rv-link"
RVU=https://github.com/acme/demo/pull
RV() { PATH="$T/ghbin:$PATH" HOME="$T/rvhome" "$M" spawn "$@" --mode headless --agent "$H" 2>&1; }
RVT() { echo "$MINION_HOME/host/tasks/$1"; }
RVM() { sed -n "s/^$2=//p" "$MINION_HOME/tasks/$1/meta"; }
out=$(RV rx --kind review --project rvp); rc=$?
check "a review needs --pr" '[ $rc != 0 ] && printf "%s" "$out" | grep -q "kind review needs --pr"'
check "--pr is only for reviews" 'RV rx --kind ship --project rvp --task x --pr $RVU/7 | grep -q "pr is only for --kind review"'
check "--base does not apply to a review" 'RV rx --kind review --project rvp --pr $RVU/7 --base main | grep -q "base does not apply to a review"'
check "--pr must be a PR URL" 'RV rx --kind review --project rvp --pr https://github.com/acme/demo/issues/7 | grep -q "must be a full GitHub PR URL"'
check "a PR from another repo is refused" 'RV rx --kind review --project rvp --pr https://github.com/other/demo/pull/7 | grep -q "is in other/demo, but project rvp is acme/demo"'
check "a PR closed without merging is refused" 'RV rx --kind review --project rvp --pr $RVU/60 | grep -q "is CLOSED; only open or merged PRs can be reviewed"'
check "--task is still required for ship and research" 'RV rx --kind ship --project rvp | grep -q "task or --task-file is required" && RV rx --kind research --project rvp | grep -q "task or --task-file is required"'
check "a missing --review-skill is refused" 'RV rx --kind review --project rvp --pr $RVU/7 --review-skill nosuch | grep -q "review skill nosuch not found on local (looked in" && [ ! -e "$MINION_HOME/host/worktrees/rx" ] && [ ! -e "$MINION_HOME/tasks/rx" ]'
check "a bad review skill name is refused" 'RV rx --kind review --project rvp --pr $RVU/7 --review-skill "a/../b" | grep -q "bad review skill name a/../b"'
RV rv1 --kind review --project rvp --pr $RVU/7 --review-skill rv-test >/dev/null
# (the fake worker's first turn adds a commit on top, so HEAD may already be one further)
check "a review worktree is at the PR head" 'W=$MINION_HOME/host/worktrees/rv1; [ "$(git -C "$W" rev-parse HEAD)" = "$PRHEAD" ] || [ "$(git -C "$W" rev-parse HEAD~1)" = "$PRHEAD" ]'
check "a review records the PR and head, never pr=" '[ "$(RVM rv1 review_pr)" = $RVU/7 ] && [ "$(RVM rv1 review_head)" = "$PRHEAD" ] && ! grep -q "^pr=" "$MINION_HOME/tasks/rv1/meta" && [ ! -s "$MINION_HOME/tasks/rv1/prs" ]'
check "a review brief has the review instructions and the PR" 'grep -q "^# Definition of done (review)" "$MINION_HOME/tasks/rv1/brief.md" && grep -q "$RVU/7" "$MINION_HOME/tasks/rv1/brief.md" && ! grep -q "{{" "$MINION_HOME/tasks/rv1/brief.md"'
check "status shows the reviewed PR" '"$M" status | grep "^rv1 " | grep -q "$RVU/7"'
check "a user review skill is copied whole into the task folder" '[ "$(RVM rv1 review_skill_from)" = user ] && grep -q "user review skill" "$(RVT rv1)/review-skill/SKILL.md" && [ -f "$(RVT rv1)/review-skill/checklist.md" ] && grep -q "$(RVT rv1)/review-skill/SKILL.md" "$MINION_HOME/tasks/rv1/brief.md"'
RV rv2 --kind review --project rvp --pr https://github.com/Acme/Demo/pull/7/ --review-skill rv-link >/dev/null
check "a symlinked skill is copied with its contents" '[ "$(RVM rv2 review_skill_from)" = user ] && [ ! -L "$(RVT rv2)/review-skill" ] && [ ! -L "$(RVT rv2)/review-skill/SKILL.md" ] && grep -q "user review skill" "$(RVT rv2)/review-skill/SKILL.md"'
"$M" done rv2 --discard >/dev/null
RV rv3 --kind review --project rvp --pr $RVU/7 --review-skill rv-proj >/dev/null
check "a project skill comes from the base branch, not the PR head" '[ "$(RVM rv3 review_skill_from)" = project ] && grep -q "base version" "$(RVT rv3)/review-skill/SKILL.md" && grep -q "pr version" "$MINION_HOME/host/worktrees/rv3/.claude/skills/rv-proj/SKILL.md"'
"$M" done rv3 --discard >/dev/null
RV rv4 --kind review --project rvq --pr $RVU/7 > "$T/rv4.out"
check "a project's missing skill warns and falls back to the built-in review" 'grep -q "review skill nosuch not found on local; using the built-in review" "$T/rv4.out" && [ "$(RVM rv4 review_skill_from)" = builtin ] && grep -q "Focus areas, in order" "$MINION_HOME/tasks/rv4/brief.md" && [ ! -e "$(RVT rv4)/review-skill" ]'
"$M" done rv4 --discard >/dev/null
check "init leaves REVIEW_SKILL empty: no review skill unless configured" 'grep -q "^REVIEW_SKILL= " "$MINION_HOME/config" && ! grep -q "review-pr" "$MINION_HOME/config" "$ROOT/lib/common.sh"'
RV rv0 --kind review --project rvp --pr $RVU/7 > "$T/rv0.out"
check "with no skill configured anywhere, a review uses the built-in review without a warning" '[ "$(RVM rv0 review_skill_from)" = builtin ] && grep -q "Focus areas, in order" "$MINION_HOME/tasks/rv0/brief.md" && ! grep -q "not found" "$T/rv0.out" && [ ! -e "$(RVT rv0)/review-skill" ]'
"$M" done rv0 --discard >/dev/null
echo "REVIEW_SKILL=rv-test" >> "$MINION_HOME/config"
RV rv7 --kind review --project rvp --pr $RVU/7 >/dev/null
check "REVIEW_SKILL in config picks the skill when neither the project nor spawn names one" '[ "$(RVM rv7 review_skill)" = rv-test ] && [ "$(RVM rv7 review_skill_from)" = user ] && grep -q "user review skill" "$(RVT rv7)/review-skill/SKILL.md"'
"$M" done rv7 --discard >/dev/null
RV rv5 --kind review --project rvp --pr $RVU/7 --review-skill none >/dev/null
check "--review-skill none uses the built-in review even when REVIEW_SKILL names one" '[ "$(RVM rv5 review_skill_from)" = builtin ] && grep -q "Focus areas, in order" "$MINION_HOME/tasks/rv5/brief.md"'
"$M" done rv5 --discard >/dev/null
"$M" project add rva https://github.com/acme/demo.git - - clone="$T/rvcheckout" review-auto-approve=true >/dev/null
RV rv6 --kind review --project rva --pr $RVU/8 --review-skill none >/dev/null
check "a merged PR can be reviewed at its head, and its brief allows posting on it" 'W=$MINION_HOME/host/worktrees/rv6; { [ "$(git -C "$W" rev-parse HEAD)" = "$PR8HEAD" ] || [ "$(git -C "$W" rev-parse HEAD~1)" = "$PR8HEAD" ]; } && [ "$(RVM rv6 review_state)" = MERGED ] && [ "$(RVM rv6 review_head)" = "$PR8HEAD" ] && grep -q "which was MERGED when this task started" "$MINION_HOME/tasks/rv6/brief.md" && grep -q "Post only if it is .OPEN. or .MERGED." "$MINION_HOME/tasks/rv6/brief.md"'
check "project opt-in is recorded only for newly spawned reviews of opted-in projects" '[ "$(RVM rv6 review_auto_approve)" = true ] && [ -z "$(RVM rv1 review_auto_approve)" ]'
"$M" done rv6 --discard >/dev/null
wait_for 15 'idle rv1 needs-decision'
LIB meta_set rv1 slack_channel DREV
LIB meta_set rv1 slack_ts 8.1
review_dm() {
  MINION_ROOT="$ROOT" python3 -IB - "$ROOT/slack" "$1" "${2:-rv1}" "${3:-8.1}" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import bridge

event = dict(type="message", user="UOWN", channel="DREV", channel_type="im",
             thread_ts=sys.argv[4], text=sys.argv[2])
routed = bridge.route(event, "UBOT", "UOWN", bridge.task_for_thread)
assert routed == (sys.argv[3], sys.argv[2]), routed
code, output = bridge.minion(*bridge.command(routed, "im"))
assert code == 0, output
PY
}
RV_INBOX="$MINION_HOME/sup-received.log"
review_dm 'Is actual_close_date always set?'
wait_for 15 'turn_finished rv1 2 && grep -qF "[rv1] answer: Is actual_close_date always set? No: older records may omit it." "$RV_INBOX"'
check "a question from the Slack DM runs a headless turn and leaves the decision pending" '
  turn_finished rv1 2 && idle rv1 needs-decision &&
  grep -qF "[rv1] answer: Is actual_close_date always set? No: older records may omit it." "$RV_INBOX" &&
  [ "$(RVM rv1 dm_seq)" = 1 ] && [ -z "$(RVM rv1 decided_1)" ] && [ -z "$(RVM rv1 review_done)" ]'
review_dm 'Legacy question?'
wait_for 15 'turn_finished rv1 3 && grep -qF "[rv1] answer: Legacy question? It is optional." "$RV_INBOX"'
review_dm 'Another legacy question?'
wait_for 15 'turn_finished rv1 4 && grep -qF "[rv1] answer: Another legacy question? It is optional." "$RV_INBOX"'
check "legacy reports stay answers across watcher polls and log the old template once" '
  turn_finished rv1 4 && idle rv1 needs-decision &&
  grep -qF "[rv1] answer: Legacy question? It is optional." "$RV_INBOX" &&
  grep -qF "[rv1] answer: Another legacy question? It is optional." "$RV_INBOX" &&
  [ -z "$(RVM rv1 review_done)" ] &&
  [ "$(grep -c "review rv1 used the legacy template" "$MINION_HOME/state/minion.log")" = 1 ]'
review_dm 'post: none'
wait_for 15 'turn_finished rv1 5 && idle rv1 done'
check "the recorded Slack decision still lets the review finish" '
  idle rv1 done && [ "$(RVM rv1 review_done)" = 1 ] && RVM rv1 decided_1 | grep -q "^slack-dm|.*|post: none$"'
review_dm 'What about new records?'
wait_for 15 'turn_finished rv1 6 && grep -qF "[rv1] answer: What about new records? Yes, new records have it." "$RV_INBOX"'
check "a Slack question after completion runs another turn and keeps the review done" '
  turn_finished rv1 6 && idle rv1 done && [ "$(RVM rv1 review_done)" = 1 ] &&
  grep -qF "[rv1] answer: What about new records? Yes, new records have it." "$RV_INBOX" &&
  ! grep -Eq "working: new message after done|paused: turn ended without a status report" "$(RVT rv1)/status"'
check "prune keeps a review that reported done without a report" 'P | grep -q "rv1 .*keep: reported done but wrote no report"'
"$M" send rv1 report >/dev/null
wait_for 15 'idle rv1 done && [ -s "$(RVT rv1)/report.md" ]'
check "prune finishes a review that wrote its report" 'P --yes | grep -q "rv1 .*cleaned up: worker reported done"'
check "cleanup deletes the review branch and keeps the report" '! git -C "$T/rvcheckout" rev-parse -q --verify refs/heads/minion/rv1 >/dev/null && "$M" report rv1 | grep -q "Answer: 42"'
check "a review's report downloads as markdown (CLI and web)" '[ "$("$M" report rv1 --save "$T/dl")" = "$T/dl/rv1-report.md" ] && grep -q "Answer: 42" "$T/dl/rv1-report.md" && curl -s -D "$T/rv.h" -o "$T/rv.body" -b "$T/jar" "http://127.0.0.1:$PORT/report/rv1?download=1" && head -n 1 "$T/rv.h" | grep -q " 200" && cmp -s "$T/rv.body" "$T/dl/rv1-report.md" && grep -i "^content-disposition:" "$T/rv.h" | grep -q "filename=\"rv1-report.md\""'

# Start the real watcher with offline Slack transport and commit-bound GitHub fixtures.
"$M" down >/dev/null
mv "$T/ghbin/gh" "$T/ghbin/gh-view"
export REVIEW_FIXTURE_DIR="$T"
jq --arg h "$PRHEAD" '.data.repository.pullRequest |=
  (.headRefOid = $h | .statusCheckRollup.commit.oid = $h)' "$ROOT/tests/data/review-approval.json" > "$T/approval.json"
cat > "$T/ghbin/gh" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "api --hostname github.com graphql "*)
    echo read >> "$REVIEW_FIXTURE_DIR/approval.log"
    cat "$REVIEW_FIXTURE_DIR/approval.json" ;;
  "api --hostname github.com repos/acme/demo/pulls/7/reviews --method POST --input -")
    payload=$(cat)
    printf '%s\n' "$payload" >> "$REVIEW_FIXTURE_DIR/approval.log"
    jq -c '{state: "APPROVED", commit_id, html_url: "https://github.com/acme/demo/pull/7#pullrequestreview-42"}' <<< "$payload" ;;
  "api repos/acme/demo/pulls/7/reviews --method POST --input "*)
    cat "$6" >> "$REVIEW_FIXTURE_DIR/comments.log" || exit 1
    echo '{"html_url":"https://github.com/acme/demo/pull/7#pullrequestreview-17"}' ;;
  *) exec "$(dirname "$0")/gh-view" "$@" ;;
esac
EOF
# Stub transport only. The bridge routing below uses the real Python code.
cat > "$T/ghbin/curl" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *https://slack.com/api/*) printf '%s\n' "${!#}" | jq -c . >> "$REVIEW_FIXTURE_DIR/slack.log"
    echo '{"ok":true,"ts":"60.1"}' ;;
  *) exec /usr/bin/curl "$@" ;;
esac
EOF
cat > "$T/ghbin/slack-python" <<'EOF'
#!/usr/bin/env bash
[ "$1" != -c ] || exit 0
exec sleep 600
EOF
chmod +x "$T/ghbin/"{gh,curl,slack-python}
printf 'SLACK_ENABLED=1\nSLACK_OWNER_ID=UOWN\nSLACK_PYTHON=%s\n' "$T/ghbin/slack-python" >> "$MINION_HOME/config"
printf 'SLACK_BOT_TOKEN=fixture\nSLACK_APP_TOKEN=fixture\n' > "$MINION_HOME/secrets"
echo DREV > "$MINION_HOME/state/slack.dm"
"$M" up >/dev/null

RV rv-report-blocker --kind review --project rva --pr "$RVU/7" --slack-thread CREV:9.1 >/dev/null
wait_for 15 'idle rv-report-blocker done && [ -s "$T/slack.log" ] && grep -qF "[rv-report-blocker] done:" "$RV_INBOX"'
check "a quiet review finishes without a question and delivers its private blocker only to the owner" '
  [ "$(RVM rv-report-blocker review_report)" = 1 ] && [ -z "$(RVM rv-report-blocker dm_seq)" ] &&
  grep -qF "| high | HIGH, MEDIUM | posted right away" "$(RVT rv-report-blocker)/brief.md" &&
  grep -qF "Skip any finding that an existing review comment already raises" "$(RVT rv-report-blocker)/brief.md" &&
  ! grep -qF "Your call:" "$(RVT rv-report-blocker)/brief.md" &&
  RVM rv-report-blocker review_approval | grep -q "blocking findings" &&
  grep -qF "[quiet: not posted to the shared Slack thread CREV:9.1" "$RV_INBOX" &&
  jq -es "length == 1 and all(.[]; .channel == \"DREV\" and
    any(.blocks[]; .text.text? | strings | contains(\"unresolved blocker\")) and
    all(.blocks[]; .type != \"actions\"))" "$T/slack.log" &&
  [ ! -e "$T/approval.log" ] && [ ! -e "$T/comments.log" ]'
"$M" done rv-report-blocker --discard >/dev/null

RV rv-report-posted --kind review --project rva --pr "$RVU/7" --slack-thread DREV:9.2 >/dev/null
wait_for 15 'idle rv-report-posted done && grep -q "pullrequestreview-17" "$T/slack.log"'
check "a review started in the Slack DM reports the posted finding and its review link and keeps deduplicated findings private" '
  [ -z "$(RVM rv-report-posted dm_seq)" ] &&
  jq -es "length == 1 and .[0].event == \"COMMENT\"" "$T/comments.log" &&
  jq -es "any(.[]; .channel == \"DREV\" and .thread_ts == \"9.2\" and
    any(.blocks[]; .text.text? | strings | contains(\"pullrequestreview-17\") and contains(\"Retries indefinitely\")) and
    any(.blocks[]; .text.text? | strings | contains(\"Data could be lost\") and contains(\"already raised by dev\")) and
    all(.blocks[]; .type != \"actions\"))" "$T/slack.log"'
"$M" done rv-report-posted --discard >/dev/null

RV rv-report-ok --kind review --project rva --pr "$RVU/7" >/dev/null
wait_for 15 'idle rv-report-ok done && grep -q "pullrequestreview-42" "$T/slack.log" && grep -qF "[rv-report-ok] done:" "$RV_INBOX"'
check "an opted-in terminal review with Slack DMs auto-approves with a private non-blocking note and no GitHub comments" '
  [ "$(RVM rv-report-ok review_report)" = 1 ] && [ -z "$(RVM rv-report-ok dm_seq)" ] &&
  tail -n 1 "$T/approval.log" | jq -e --arg h "$PRHEAD" ".event == \"APPROVE\" and .commit_id == \$h" >/dev/null &&
  grep -qF "GitHub approval submitted" "$RV_INBOX" &&
  jq -es "length == 1" "$T/comments.log" >/dev/null &&
  jq -es "any(.[]; .channel == \"DREV\" and
    any(.blocks[]; .text.text? | strings | contains(\"No comments posted\")) and
    any(.blocks[]; .text.text? | strings | contains(\"Private &lt;retry note&gt;\")) and
    all(.blocks[]; .type != \"actions\"))" "$T/slack.log"'
review_dm 'What about new records?' rv-report-ok 60.1
wait_for 15 'turn_finished rv-report-ok 2 && grep -qF "[rv-report-ok] answer:" "$RV_INBOX"'
check "the Slack bridge routes review follow-up questions without opening a comment decision" '
  turn_finished rv-report-ok 2 && idle rv-report-ok done && [ -z "$(RVM rv-report-ok dm_seq)" ] &&
  grep -qF "[rv-report-ok] answer:" "$RV_INBOX" && [ "$(grep -c ^read$ "$T/approval.log")" = 1 ]'
"$M" done rv-report-ok --discard >/dev/null

# Review workers may post their review: Claude gets allow rules scoped to the PR (the auto-mode classifier can't refuse it)
SETTINGS() {  # <launch command>: print its --settings JSON
  eval "set -- $1"; while [ $# -gt 0 ]; do [ "$1" = --settings ] && { printf '%s' "$2"; return; }; shift; done
}
for k in ship research review; do
  mkdir -p "$MINION_HOME/tasks/pp$k" "$T/pptask$k"
  printf 'id=pp%s\nkind=%s\nproject=demo\nhost=local\nagent=claude\nmode=interactive\nsession_uuid=U\nworktree=%s\ntask_dir=%s\nstate=working\ncreated=1\n' "$k" "$k" "$T" "$T/pptask$k" > "$MINION_HOME/tasks/pp$k/meta"
done
echo "review_pr=https://github.com/owner/repo/pull/123" >> "$MINION_HOME/tasks/ppreview/meta"
sed 's/^mode=interactive$/mode=headless/' "$MINION_HOME/tasks/ppreview/meta" > "$T/pphl.meta"
mkdir -p "$MINION_HOME/tasks/pphl"; sed 's/^id=ppreview$/id=pphl/' "$T/pphl.meta" > "$MINION_HOME/tasks/pphl/meta"
PPOUT="$T/pp.out" LIB eval '
  agent_trust() { :; }; host_write() { if [ "${2##*/}" = runner.env ]; then cat >> "$PPOUT.hl"; else cat >/dev/null; fi; }
  host_run() { cat >/dev/null; printf "%s\n" "$5" > "$PPOUT.$2"; }
  for k in ship research review hl; do start_worker_session pp$k fresh; done'
check "a Claude review worker starts with allow rules for posting a COMMENT review and replies on its PR only" 'S=$(SETTINGS "$(sed "s/; printf .*//" "$T/pp.out.minion-ppreview")"); printf "%s" "$S" | python3 -c "import json,sys; d=json.load(sys.stdin); a=d[\"permissions\"][\"allow\"]; assert d[\"editorMode\"]==\"normal\"; assert \"Bash(gh api repos/owner/repo/pulls/123/reviews *)\" in a; assert \"Bash(gh api -X POST repos/owner/repo/pulls/123/reviews *)\" in a; assert \"Bash(gh api repos/owner/repo/pulls/123/comments/*/replies *)\" in a; assert \"Bash(gh pr review https://github.com/owner/repo/pull/123 --comment *)\" in a; assert \"Bash(gh pr comment https://github.com/owner/repo/pull/123 *)\" in a; assert \"Edit(/$T/pptaskreview/review-*.json)\" in a; assert \"Edit(/$T/pptaskreview/findings.json)\" in a; assert all(\"pulls/123\" in r or \"pull/123\" in r or r.startswith(\"Edit(\") for r in a)"'
check "... nothing broader: no blanket gh rule, no approve or request-changes" 'SETTINGS "$(sed "s/; printf .*//" "$T/pp.out.minion-ppreview")" | python3 -c "import json,sys; a=json.load(sys.stdin)[\"permissions\"][\"allow\"]; assert len(a)==10; assert not any(r in (\"Bash(gh *)\", \"Bash(gh api *)\", \"Bash(gh pr *)\") or \"approve\" in r or \"request\" in r for r in a)"'
check "... headless review turns (and take-over) carry them too" '(. "$T/pp.out.hl"; for c in "$HL_FIRST" "$HL_NEXT" "$HL_TAKE"; do SETTINGS "$c" | grep -q "pulls/123/reviews" || exit 1; done)'
check "ship and research workers get no allow rules" '[ -s "$T/pp.out.minion-ppresearch" ] && ! grep -q permissions "$T/pp.out.minion-ppship" && ! grep -q permissions "$T/pp.out.minion-ppresearch" && grep -q editorMode "$T/pp.out.minion-ppship"'
check "with AGENT_VIM=1 a review worker still gets its allow rules" 'LIB eval "AGENT_VIM=1 AGENT_REVIEW_PR=https://github.com/owner/repo/pull/123 agent_launch_cmd claude U x go" > "$T/pp.vim"; SETTINGS "$(cat "$T/pp.vim")" | grep -q "pulls/123/reviews" && ! grep -q editorMode "$T/pp.vim"'
check "the review brief says posting is authorized, as a COMMENT, and how to report a refused post" 'grep -q "^\*\*Posting is authorized.\*\*" "$ROOT/templates/dod-review.md" && grep -q "never APPROVE or REQUEST_CHANGES" "$ROOT/templates/dod-review.md" && grep -q "posting the review was refused by .*the review is ready in {{TASK_DIR}}/review-<k>.json" "$ROOT/templates/dod-review.md"'

finish
