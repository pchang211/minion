#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

fake_gh

# PR babysitting: only changes the worker can act on reach it. Runs one poll at a
# time against the stand-in gh (the watcher is stopped).
mkdir -p "$T/bstask/inbox/handled" "$MINION_HOME/tasks/bs1"
git clone -q "$T/origin.git" "$T/bswt"; git -C "$T/bswt" checkout -q -b minion/bs1; git -C "$T/bswt" commit -q --allow-empty -m "bs work"
HEAD_A=$(git -C "$T/bswt" rev-parse HEAD)
printf 'id=bs1\nkind=ship\nproject=demo\nhost=local\nmode=headless\nbranch=minion/bs1\nbase=main\nworktree=%s\ntask_dir=%s\nstate=pr\npr=https://github.com/example/demo/pull/9\ncreated=1\n' "$T/bswt" "$T/bstask" > "$MINION_HOME/tasks/bs1/meta"
echo 'pr_sig=OPEN|false|MERGEABLE||true||0|0|abcdef12' >> "$MINION_HOME/tasks/bs1/meta"   # recorded by an older minion
PRJ() {  # <state> <mergeable> <draft> <head> <comments> <checks: pending|green|lint-failing>
  local checks
  case "$6" in
    pending) checks='[{"name":"test","status":"IN_PROGRESS","conclusion":""}]' ;;
    green) checks='[{"name":"test","status":"COMPLETED","conclusion":"SUCCESS"},{"name":"lint","status":"COMPLETED","conclusion":"SUCCESS"}]' ;;
    lint-failing) checks='[{"name":"test","status":"COMPLETED","conclusion":"SUCCESS"},{"name":"lint","status":"COMPLETED","conclusion":"FAILURE"}]' ;;
  esac
  jq -n --arg s "$1" --arg m "$2" --argjson d "$3" --arg h "$4" --argjson nc "$5" --argjson c "$checks" \
    '{state: $s, isDraft: $d, mergeable: $m, reviewDecision: "", headRefOid: $h, headRefName: "minion/bs1", baseRefName: "main", statusCheckRollup: $c, comments: [range($nc) | {}], reviews: []}' > "$T/pr.json"
  LIB babysit_task bs1
}
NMSG() { ls "$T/bstask/inbox/"*.msg 2>/dev/null | wc -l | tr -d ' '; }
ALL() { cat "$T/bstask/inbox/"*.msg; }   # message names sort by second, so check all (counts show which are new)
PRJ OPEN MERGEABLE false "$HEAD_A" 0 pending
check "the first poll (even after an older minion's record) only records the PR" '[ "$(NMSG)" = 0 ]'
PRJ OPEN UNKNOWN false "$HEAD_A" 0 pending; PRJ OPEN MERGEABLE false "$HEAD_A" 0 pending; PRJ OPEN UNKNOWN false "$HEAD_A" 0 pending
check "mergeability flipping to UNKNOWN and back is not news" '[ "$(NMSG)" = 0 ]'
PRJ OPEN MERGEABLE false "$HEAD_A" 0 green
check "all checks passing is news" '[ "$(NMSG)" = 1 ] && ALL | grep -q "changed: all checks passed"'
PRJ OPEN UNKNOWN false "$HEAD_A" 0 green; PRJ OPEN MERGEABLE false "$HEAD_A" 0 green
check "... once per commit" '[ "$(NMSG)" = 1 ]'
PRJ OPEN MERGEABLE false "$HEAD_A" 0 lint-failing
check "a newly failing check is news" '[ "$(NMSG)" = 2 ] && ALL | grep -q "changed: failing checks: lint"'
git -C "$T/bswt" commit -q --allow-empty -m "fix lint"; HEAD_B=$(git -C "$T/bswt" rev-parse HEAD)
PRJ OPEN MERGEABLE false "$HEAD_B" 0 pending
check "the worker's own push is not news" '[ "$(NMSG)" = 2 ]'
PRJ OPEN MERGEABLE false 0123456789abcdef0123456789abcdef01234567 0 pending
check "commits from someone else are news" '[ "$(NMSG)" = 3 ] && ALL | grep -q "new commits pushed by someone else"'
PRJ OPEN MERGEABLE false 0123456789abcdef0123456789abcdef01234567 2 pending
check "new comments are news" '[ "$(NMSG)" = 4 ] && ALL | grep -q "2 new comment(s)"'
PRJ OPEN CONFLICTING false 0123456789abcdef0123456789abcdef01234567 2 pending
check "a real merge conflict is news" '[ "$(NMSG)" = 5 ] && ALL | grep -q "now has merge conflicts"'
PRJ OPEN UNKNOWN false 0123456789abcdef0123456789abcdef01234567 2 pending
check "UNKNOWN keeps the last known conflict" '[ "$(NMSG)" = 5 ]'
PRJ MERGED MERGEABLE false 0123456789abcdef0123456789abcdef01234567 2 green
check "a merge tells the worker to finish" '[ "$(NMSG)" = 6 ] && ALL | grep -q "was merged, and every PR of this task is now merged or closed. Report done"'

# One task, several PRs: a 3-PR stack, reported, followed, merged in order, cleaned up.
U=https://github.com/example/demo/pull
mkdir -p "$T/mstask/inbox/handled" "$MINION_HOME/tasks/ms1"
printf 'id=ms1\nkind=ship\nproject=demo\nhost=local\nmode=headless\nbranch=minion/ms1\nbase=main\nworktree=%s\ntask_dir=%s\nstate=working\ncreated=1\n' "$T/mswt" "$T/mstask" > "$MINION_HOME/tasks/ms1/meta"
git clone -q "$T/origin.git" "$T/mswt"
git -C "$T/mswt" checkout -q -b minion/ms1; git -C "$T/mswt" commit -q --allow-empty -m "part 1"
git -C "$T/mswt" checkout -q -b minion/ms1.2; git -C "$T/mswt" commit -q --allow-empty -m "part 2"
git -C "$T/mswt" push -q origin minion/ms1 minion/ms1.2 2>/dev/null
MSN() { ls "$T/mstask/inbox/"*.msg 2>/dev/null | wc -l | tr -d ' '; }
MSALL() { cat "$T/mstask/inbox/"*.msg; }
LIB handle_status_line ms1 "1 pr: $U/31 (part 1 of 3)"
LIB handle_status_line ms1 "2 blocked: waiting for $U/99 to merge first"
LIB handle_status_line ms1 "3 pr: $U/32 (part 2 of 3)"
check "each pr: report adds a PR to the task, with the plan's size" '[ "$(LIB pr_count ms1)" = 2 ] && grep -q "^prs_planned=3$" "$MINION_HOME/tasks/ms1/meta"'
check "a PR mentioned in another report is not taken as the task's" '! grep -q "pull/99" "$MINION_HOME/tasks/ms1/prs"'
PRF 31 OPEN minion/ms1 main; PRF 32 OPEN minion/ms1.2 minion/ms1
LIB babysit_task ms1
check "the watcher follows every PR and learns its branches" 'grep -q "^pr1_branch=minion/ms1$" "$MINION_HOME/tasks/ms1/meta" && grep -q "^pr2_base=minion/ms1$" "$MINION_HOME/tasks/ms1/meta" && [ "$(MSN)" = 0 ]'
check "status sums up the PRs" '"$M" status | grep "^ms1 " | grep -q "2 PRs: 0 merged, 2 open"'
check "merge needs --pr when a task has several open PRs" '"$M" merge ms1 --approved "yes" 2>&1 | grep -q "2 open PRs"'
check "a stacked PR cannot be merged before the one under it" 'PATH="$T/ghbin:$PATH" "$M" merge ms1 --pr 2 --approved "yes" 2>&1 | grep -q "stacked on PR 1"'
PATH="$T/ghbin:$PATH" "$M" merge ms1 --pr 1 --approved "merge part 1" >/dev/null
check "merging one PR records that PR's approval" 'grep -q "^$U/31$" "$T/merged" && grep -q "^pr1_merge_approved=merge part 1$" "$MINION_HOME/tasks/ms1/meta"'
PRF 31 MERGED minion/ms1 main
LIB babysit_task ms1
check "a merge in the stack tells the worker which PR to rebase" '[ "$(MSN)" = 1 ] && MSALL | grep -q "PR 2 ($U/32) is stacked on it: rebase its branch minion/ms1.2 onto origin/main"'
check "the task carries on while PRs remain" '[ "$(sed -n "s/^state=//p" "$MINION_HOME/tasks/ms1/meta")" != merged ]'
PRF 32 OPEN minion/ms1.2 main
LIB babysit_task ms1
PATH="$T/ghbin:$PATH" "$M" merge ms1 --pr 2 --approved "merge part 2" >/dev/null
check "once rebased onto the base branch, the next PR can be merged" 'grep -q "^$U/32$" "$T/merged"'
PRF 32 MERGED minion/ms1.2 main
LIB babysit_task ms1
check "with PRs of the plan still unopened, the worker is told to open the next" 'MSALL | grep -q "your plan has 3 PRs, so open the next one"'
check "prune does not finish a task whose plan is incomplete" 'PATH="$T/ghbin:$PATH" "$M" prune | grep -q "ms1 .*keep: 2 of its 3 planned PRs are done"'
git -C "$T/mswt" checkout -q -b minion/ms1.3 origin/main; git -C "$T/mswt" commit -q --allow-empty -m "part 3"; git -C "$T/mswt" push -q origin minion/ms1.3 2>/dev/null
LIB handle_status_line ms1 "4 pr: $U/34 (part 3 of 3)"
PRF 34 OPEN minion/ms1.3 main; LIB babysit_task ms1
PRF 34 MERGED minion/ms1.3 main; LIB babysit_task ms1
check "when every PR of the plan is finished, the task is" 'MSALL | grep -q "every PR of this task is now merged or closed. Report done" && [ "$(sed -n "s/^state=//p" "$MINION_HOME/tasks/ms1/meta")" = merged ]'
git -C "$T/mswt" checkout -q minion/ms1.2; git -C "$T/mswt" commit -q --allow-empty -m "unpushed"
check "cleanup checks every branch of the task for unpushed work" 'PATH="$T/ghbin:$PATH" "$M" prune | grep -q "ms1 .*cleanup refuses: 1 commit(s) on minion/ms1.2 not pushed"'
git -C "$T/mswt" push -q origin minion/ms1.2 2>/dev/null
check "a finished multi-PR task can be cleaned up" 'PATH="$T/ghbin:$PATH" "$M" prune | grep -q "ms1 .*would clean up: all 3 PRs merged or closed"'

# The PR limit, and PRs from someone else's branch
mkdir -p "$T/cptask/inbox/handled" "$MINION_HOME/tasks/cp1"
printf 'id=cp1\nkind=ship\nproject=demo\nhost=local\nmode=headless\nbranch=minion/cp1\nbase=main\nworktree=%s\ntask_dir=%s\nstate=working\ncreated=1\n' "$T/mswt" "$T/cptask" > "$MINION_HOME/tasks/cp1/meta"
for k in 41 42 43 44 45 46; do LIB handle_status_line cp1 "$k pr: $U/$k"; done
check "a task follows at most MAX_PRS PRs" '[ "$(LIB pr_count cp1)" = 5 ] && grep -rq "not following $U/46: this task already has 5 PRs" "$MINION_HOME/supervisor/inbox"'
PRF 41 OPEN someone/else main; for k in 42 43 44 45; do PRF $k OPEN "minion/cp1.$((k - 40))" main; done
LIB babysit_task cp1
check "a PR from a branch that isn't the task's is not followed" 'grep -q "^pr1_state=FOREIGN$" "$MINION_HOME/tasks/cp1/meta" && cat "$T/cptask/inbox/"*.msg | grep -q "not following $U/41"'
check "and cannot be merged with minion merge" 'PATH="$T/ghbin:$PATH" "$M" merge cp1 --pr 1 --approved "yes" 2>&1 | grep -q "not one of cp1.s branches"'
mkdir -p "$T/nmtask/inbox/handled" "$MINION_HOME/tasks/nm1"
printf 'id=nm1\nkind=ship\nproject=demo\nhost=local\nmode=headless\nbranch=minion/nm1\nbase=main\nworktree=%s\ntask_dir=%s\nstate=working\ncreated=1\n' "$T/mswt" "$T/nmtask" > "$MINION_HOME/tasks/nm1/meta"
LIB handle_status_line nm1 "1 pr: $U/51"
jq -n --arg h "$(git -C "$T/mswt" rev-parse HEAD)" '{state: "OPEN", isDraft: false, mergeable: "MERGEABLE", reviewDecision: "", headRefOid: $h, headRefName: "someone/ticket-51", baseRefName: "main", statusCheckRollup: [], comments: [], reviews: []}' > "$T/pr-51.json"
LIB babysit_task nm1
check "a PR under the project's own branch name is followed when its commits are the worker's" 'grep -q "^pr1_state=OPEN$" "$MINION_HOME/tasks/nm1/meta" && grep -q "^pr1_branch=someone/ticket-51$" "$MINION_HOME/tasks/nm1/meta"'
check "and can be merged with the user's approval" 'PATH="$T/ghbin:$PATH" "$M" merge nm1 --approved "yes" >/dev/null && grep -q "^$U/51$" "$T/merged"'

finish
