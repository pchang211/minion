# shellcheck shell=bash
# minion prune: tidy up after finished tasks. Dry run unless --yes.
#
# "Finished" comes from evidence, not just the worker's last report:
#   ship with a PR    GitHub's PR state, read live: MERGED or CLOSED is finished,
#                     OPEN is not, whatever the worker last said
#   ship, no PR       the worker's last report is done or failed
#   research, review  the worker reported failed, or done with a report written
# and a headless worker must not be in the middle of a turn. Finished research
# tasks are kept anyway (listed as "kept (research, open until you close it)"):
# they stay open until the user closes them (minion done <id>, the web page or
# the TUI), or prune runs with --include-research. Cleanup itself
# (minion done) still refuses uncommitted or unpushed ship work, so a wrong
# verdict cannot lose work.
#
# Steps:
#   1. clean up finished tasks that still have a worktree (minion done)
#   2. for cleaned-up ship tasks: delete the local minion/<id> branch once its
#      work is on the remote (or its PR was merged or closed); with --remote,
#      also delete the remote branch once the work landed in the base branch
#      (PR merged, or the branch is contained in origin/<base>)
#   3. delete the records (here and on the host) of tasks cleaned up more than
#      --older-than days ago (default PRUNE_DAYS); a ship whose local branch is
#      still kept keeps its record too
#   4. git worktree prune in every project clone

file_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"; }

# When a task was cleaned up; older records without archived_at use the meta file's age.
archived_at() {  # <id>
  local t; t=$(meta_get "$1" archived_at)
  [ -n "$t" ] || t=$(file_mtime "$(meta_file "$1")")
  echo "${t:-0}"
}

# One PR's state: recorded once it is merged or closed, otherwise read live.
pr_state() {  # <id> <n> -> MERGED | CLOSED | OPEN | FOREIGN | (empty: cannot tell)
  local st; st=$(meta_get "$1" "pr${2}_state")
  case "$st" in MERGED|CLOSED|FOREIGN) echo "$st"; return ;; esac
  # Records from before per-PR tracking: the task's own merged state counts for its only PR.
  if [ "$2" = 1 ] && [ "$(pr_count "$1")" = 1 ]; then
    case "$(meta_get "$1" outcome)$(meta_get "$1" state)" in merged*|*merged) echo MERGED; return ;; esac
  fi
  command -v gh >/dev/null 2>&1 || return 0
  gh pr view "$(pr_url "$1" "$2")" --json state -q .state 2>/dev/null
}

# All of a task's PRs together: OPEN if any is open, MERGED when all are finished
# and at least one merged, CLOSED when all were closed, empty when one cannot be read.
task_pr_state() {  # <id>
  local id=$1 n url st any_open=0 unknown=0 merged=0
  [ "$(pr_count "$id")" -gt 0 ] || return 0
  while read -r n url; do
    st=$(pr_state "$id" "$n")
    case "$st" in OPEN) any_open=1 ;; MERGED) merged=1 ;; CLOSED|FOREIGN) ;; *) unknown=1 ;; esac
  done <<EOF
$(task_prs "$id")
EOF
  if [ "$any_open" = 1 ]; then echo OPEN
  elif [ "$unknown" = 1 ]; then :
  elif [ "$merged" = 1 ]; then echo MERGED
  else echo CLOSED
  fi
}

# Sets VERDICT (finish|keep|kept), REASON and PRSTATE for a task that is not cleaned up yet.
# kept: a finished research task, left open for the user unless PRUNE_RESEARCH=1.
task_verdict() {  # <id>
  local id=$1 kind state probe turn report
  kind=$(meta_get "$id" kind); state=$(meta_get "$id" state)
  VERDICT=keep PRSTATE=''
  if [ "$kind" = ship ] && [ "$(pr_count "$id")" -gt 0 ]; then
    local np; np=$(pr_count "$id")
    PRSTATE=$(task_pr_state "$id")
    case "$PRSTATE" in
      MERGED) VERDICT=finish; if [ "$np" = 1 ]; then REASON="PR merged"; else REASON="all $np PRs merged or closed"; fi ;;
      CLOSED) VERDICT=finish; if [ "$np" = 1 ]; then REASON="PR closed without merging"; else REASON="all $np PRs closed without merging"; fi ;;
      OPEN) if [ "$np" = 1 ]; then REASON="PR still open (worker's last report: ${state:-none})"; else REASON="$(prs_summary "$id") (worker's last report: ${state:-none})"; fi ;;
      *) if command -v gh >/dev/null 2>&1; then REASON="cannot read its PRs"; else REASON="has PRs and gh is not installed to check them"; fi ;;
    esac
    if [ "$VERDICT" = finish ] && prs_plan_incomplete "$id"; then
      VERDICT=keep REASON="$np of its $(meta_get "$id" prs_planned) planned PRs are done; the worker has more to open"
    fi
  else
    case "$state" in
      done) VERDICT=finish REASON="worker reported done" ;;
      failed) VERDICT=finish REASON="worker reported failed" ;;
      *) REASON="still ${state:-starting}" ;;
    esac
  fi
  [ "$VERDICT" = finish ] || return 0
  probe=$(host_run "$(meta_get "$id" host)" "$(meta_get "$id" task_dir)" <<'EOF' 2>/dev/null
echo "TURN $(cat "$1/hl.turn" 2>/dev/null)"
if [ -s "$1/report.md" ]; then echo "REPORT 1"; else echo "REPORT 0"; fi
EOF
)
  turn=$(printf '%s\n' "$probe" | sed -n 's/^TURN //p')
  report=$(printf '%s\n' "$probe" | sed -n 's/^REPORT //p')
  [ -s "$TASKS_DIR/$id/report.md" ] && report=1
  check_finished_evidence "$kind" "$state" "$turn" "$report"
}

# Refine an initially finished task's verdict after reading the host and cache.
check_finished_evidence() {  # <kind> <state> <turn> <has report 0|1>
  local kind=$1 state=$2 turn=$3 report=$4
  if [ "$turn" = running ] || [ "$turn" = interactive ]; then
    VERDICT=keep REASON="$REASON, but a turn is still running"
  elif [ "$turn" = editing ]; then
    VERDICT=keep REASON="$REASON, but it is on hold for minion edit"
  elif { [ "$kind" = research ] || [ "$kind" = review ]; } && [ "$state" = done ] && [ "$report" != 1 ]; then
    VERDICT=keep REASON="reported done but wrote no report"
  fi
  [ "$VERDICT" = finish ] && [ "$kind" = research ] && [ "${PRUNE_RESEARCH:-0}" != 1 ] && VERDICT=kept
  return 0
}

# Plans (and with apply=1 carries out) branch cleanup for a cleaned-up ship task:
# every branch it used (minion/<id>, minion/<id>.2 ... from its PRs, plus any other
# local minion/<id>.<n>). Prints "SAY <text>" lines, then "LOCAL 0|1" and
# "REMOTE 0|1": whether any local / remote branch remains afterwards.
branch_plan() {  # <id> <apply 0|1>
  local id=$1 host clone pairs n url b
  host=$(meta_get "$id" host)
  clone=$(meta_get "$id" clone)
  [ -n "$clone" ] || clone="$(host_root "$host")/projects/$(meta_get "$id" project)"
  pairs=''
  while read -r n url; do
    [ -n "$n" ] || continue
    b=$(meta_get "$id" "pr${n}_branch"); [ -n "$b" ] || { [ "$n" = 1 ] && b=$(meta_get "$id" branch); }
    [ -n "$b" ] && [ "$(meta_get "$id" "pr${n}_state")" != FOREIGN ] && pairs="$pairs $b=$(pr_state "$id" "$n")"
  done <<EOF
$(task_prs "$id")
EOF
  # shellcheck disable=SC2086
  host_run "$host" "$clone" "$(meta_get "$id" branch)" "$(meta_get "$id" base)" "${PRUNE_REMOTE:-0}" "$2" $pairs <<'EOF'
clone=$1 main=$2 base=$3 remote=$4 apply=$5; shift 5
[ -d "$clone/.git" ] || { echo "LOCAL 0"; echo "REMOTE 0"; exit 0; }
cd "$clone" || exit 0
# Branches with a PR come as branch=state; add the first branch and any other local minion/<id>.<n>.
list="$*"
for b in "$main" $(git for-each-ref --format='%(refname:short)' "refs/heads/$main.*"); do
  case " $list " in *" $b="*) ;; *) list="$list $b=" ;; esac
done
any_local=0 any_remote=0
for pair in $list; do
  branch=${pair%%=*} prstate=${pair#*=}
  rsha=$(git ls-remote origin "refs/heads/$branch" 2>/dev/null | cut -f1)
  landed=0; [ "$prstate" = MERGED ] && landed=1
  if [ -n "$rsha" ]; then
    git fetch -q origin "+refs/heads/$base:refs/remotes/origin/$base" "+refs/heads/$branch:refs/remotes/origin/$branch" 2>/dev/null
    [ "$landed" = 1 ] || { git merge-base --is-ancestor "$rsha" "origin/$base" 2>/dev/null && landed=1; }
  fi
  if git rev-parse -q --verify "refs/heads/$branch" >/dev/null; then
    # A merged or closed PR keeps its commits on the forge; otherwise the remote branch must contain them.
    why=''
    if [ -n "$rsha" ] && git merge-base --is-ancestor "refs/heads/$branch" "$rsha" 2>/dev/null; then why="its work is on the remote"
    elif [ "$prstate" = MERGED ]; then why="its PR was merged"
    elif [ "$prstate" = CLOSED ]; then why="its PR was closed; the commits stay on the PR"
    fi
    if [ -n "$why" ]; then
      echo "SAY delete local branch $branch ($why)"
      if [ "$apply" = 1 ]; then git branch -q -D "$branch" 2>/dev/null || { echo "SAY could not delete local branch $branch"; any_local=1; }; fi
    else
      echo "SAY keep local branch $branch: it has commits that are not on the remote"; any_local=1
    fi
  fi
  if [ -n "$rsha" ]; then
    if [ "$landed" = 1 ] && [ "$remote" = 1 ]; then
      echo "SAY delete remote branch $branch (its work landed in $base)"
      if [ "$apply" = 1 ]; then
        git push -q origin --delete "$branch" 2>/dev/null || { echo "SAY could not delete remote branch $branch"; any_remote=1; }
      fi
    else
      any_remote=1
      [ "$landed" = 1 ] && echo "SAY remote branch $branch has landed in $base (add --remote to delete it)"
    fi
  fi
done
echo "LOCAL $any_local"; echo "REMOTE $any_remote"
EOF
}

cmd_prune() {  # [--yes] [--remote] [--include-research] [--older-than <days>]
  local apply=0 days=$PRUNE_DAYS id out t cutoff host hosts='' n=0
  PRUNE_REMOTE=0 PRUNE_RESEARCH=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --yes|-y) apply=1; shift ;;
      --remote) PRUNE_REMOTE=1; shift ;;
      --include-research) PRUNE_RESEARCH=1; shift ;;
      --older-than) days=${2:-}; shift 2 || die "--older-than needs a number of days" ;;
      *) die "usage: minion prune [--yes] [--remote] [--include-research] [--older-than <days>]" ;;
    esac
  done
  case "$days" in ''|*[!0-9]*) die "--older-than needs a whole number of days" ;; esac
  local verb=would; [ "$apply" = 1 ] && verb=''
  say() { printf '  %-22s %s\n' "$1" "$2"; n=$((n + 1)); }

  echo "Tasks:"
  for id in $(task_ids); do
    [ "$(meta_get "$id" archived)" = 1 ] && continue
    task_verdict "$id"
    if [ "$VERDICT" = keep ]; then printf '  %-22s keep: %s\n' "$id" "$REASON"; continue; fi
    if [ "$VERDICT" = kept ]; then
      printf '  %-22s kept (research, open until you close it): %s; close it with minion done %s, or add --include-research\n' "$id" "$REASON" "$id"
      continue
    fi
    if [ "$apply" = 0 ]; then
      out=$(done_run "$id" 0 1 2>&1)
      case "$out" in
        ok) say "$id" "would clean up: $REASON" ;;
        refuse:*) printf '  %-22s keep: %s, but cleanup refuses: %s\n' "$id" "$REASON" "${out#refuse: }" ;;
        *) printf '  %-22s keep: cannot check its worktree: %s\n' "$id" "$out" ;;
      esac
      continue
    fi
    [ -n "$PRSTATE" ] && meta_set "$id" outcome "$(printf '%s' "$PRSTATE" | tr 'A-Z' 'a-z')"
    if out=$( (cmd_done "$id") 2>&1 ); then say "$id" "cleaned up: $REASON"
    else say "$id" "not cleaned up: ${out#minion: not cleaning up $id: }"; fi
  done

  echo "Branches and records:"
  t=$(now); cutoff=$((t - days * 86400))
  for id in $(task_ids); do
    [ "$(meta_get "$id" archived)" = 1 ] || continue
    host=$(meta_get "$id" host)
    local keep_local=0 known=1
    if host_known "$host"; then
      case " $hosts " in *" $host "*) ;; *) hosts="$hosts $host" ;; esac
    else
      known=0
    fi
    if [ "$known" = 1 ] && [ "$(meta_get "$id" kind)" = ship ] && [ "$(meta_get "$id" branches)" != gone ]; then
      [ -n "$(meta_get "$id" archived_at)" ] || [ "$apply" = 0 ] || meta_set "$id" archived_at "$(archived_at "$id")"
      out=$(branch_plan "$id" "$apply") || { printf '  %-22s cannot reach its host\n' "$id"; continue; }
      printf '%s\n' "$out" | sed -n 's/^SAY //p' | while IFS= read -r line; do
        case "$line" in delete*) printf '  %-22s %s%s\n' "$id" "${verb:+would }" "$line" ;; *) printf '  %-22s %s\n' "$id" "$line" ;; esac
      done
      printf '%s\n' "$out" | grep -q '^SAY delete' && n=$((n + 1))
      keep_local=$(printf '%s\n' "$out" | sed -n 's/^LOCAL //p')
      if [ "$apply" = 1 ] && [ "$keep_local" = 0 ] && [ "$(printf '%s\n' "$out" | sed -n 's/^REMOTE //p')" = 0 ]; then
        meta_set "$id" branches gone
      fi
    fi
    [ "$(archived_at "$id")" -le "$cutoff" ] || continue
    if [ "${keep_local:-0}" = 1 ]; then printf '  %-22s keep record: its local branch is kept\n' "$id"; continue; fi
    if [ "$known" = 0 ]; then
      if [ "$apply" = 0 ]; then say "$id" "would delete its records here (host $host is no longer registered; its files there are left alone)"; continue; fi
      rm -rf "${TASKS_DIR:?}/$id"; say "$id" "deleted its records here (host $host is no longer registered)"; continue
    fi
    if [ "$apply" = 0 ]; then say "$id" "would delete its records (cleaned up $(( (t - $(archived_at "$id")) / 86400 )) days ago)"; continue; fi
    host_run "$host" "$(meta_get "$id" task_dir)" "$id" <<'EOF' || { printf '  %-22s cannot reach its host; records kept\n' "$id"; continue; }
case "$1" in */tasks/"$2") rm -rf "$1" ;; esac
EOF
    rm -rf "${TASKS_DIR:?}/$id"
    say "$id" "deleted its records"
  done

  for host in $hosts; do
    host_run "$host" "$(host_root "$host")" "$apply" <<'EOF' 2>/dev/null | sed 's/^/  /'
for c in "$1"/projects/*/; do
  [ -d "$c/.git" ] || continue
  if [ "$2" = 1 ]; then git -C "$c" worktree prune; else git -C "$c" worktree prune -n -v 2>&1 | sed "s#^#$(basename "$c"): would #"; fi
done
EOF
  done

  echo
  if [ "$n" = 0 ]; then echo "Nothing to prune."
  elif [ "$apply" = 0 ]; then echo "Dry run: nothing changed. Run \`minion prune --yes\` to do this."
  fi
}
