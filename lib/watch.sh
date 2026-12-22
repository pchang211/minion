# shellcheck shell=bash
# The watcher: one loop that keeps the supervisor informed and PRs moving.
# Per task, per poll:
#   - copy new worker status lines; forward every non-"working" line to the supervisor
#   - re-ring unacknowledged inbox messages, then report a worker that never acks
#   - flag a pane whose screen has not changed for STALE_SECS while "working"
#   - restart a session that ended before the task finished (resuming its
#     conversation), up to AUTO_RESUME_MAX times, then report it
#   - babysit: poll the task's PR and send the worker the changes it can act on
# Plus: re-ring the supervisor when its inbox has unread messages.

# One round trip per task: liveness, pane hash, unacked count, then new status bytes.
poll_task_remote() {  # <id>
  local id=$1 rer_min
  rer_min=$(( (RERING_SECS + 59) / 60 ))
  host_run "$(meta_get "$id" host)" "$(tmux_session "minion-$id")" "$(meta_get "$id" task_dir)" "$(meta_get "$id" status_off)" "$rer_min" "$(tmux_pane "minion-$id")" <<'EOF'
s=$1 tdir=$2 off=$3 mins=$4 pane=$5
status=$tdir/status
if tmux has-session -t "$s" 2>/dev/null; then echo "ALIVE 1"; else echo "ALIVE 0"; fi
echo "HASH $(tmux capture-pane -p -t "$pane" 2>/dev/null | cksum | cut -d' ' -f1)"
echo "UNACKED $(find "$tdir/inbox" -maxdepth 1 -name '*.msg' -mmin +"$((mins - 1))" 2>/dev/null | wc -l | tr -d ' ')"
# Open both readers before counting so cleanup cannot cause a later open to fail.
size=0
if { exec 3< "$status" 4< "$status"; } 2>/dev/null; then
  size=$(wc -c <&3) || exit 1
  size=$(printf '%s' "$size" | tr -d ' ')
elif [ -e "$status" ] || { [ -d "$tdir" ] && [ ! -x "$tdir" ]; }; then
  printf 'cannot open worker status file: %s\n' "$status" >&2
  exit 1
fi
[ -d "$tdir" ] || exit 0
echo "SIZE $size"
echo "---"
[ "$size" -gt "$off" ] && tail -c +"$((off + 1))" <&4 | head -c "$((size - off))"
exit 0
EOF
}

# The Slack post for one status line, readable on its own: the task id, the line,
# and the task's PR link when it has one and the line does not already carry it:
# a ship's latest reported PR, or the PR a review is reviewing.
slack_status_text() {  # <id> <state> <message>
  local id=$1 st=$2 msg=$3 pr
  pr=$(meta_get "$id" pr) || pr=''
  [ -n "$pr" ] || pr=$(meta_get "$id" review_pr) || pr=''
  case "$msg" in *https://github.com/*/pull/[0-9]*) pr='' ;; esac
  printf '*%s* · %s: %s%s' "$id" "$st" "$msg" "${pr:+ <$pr>}"
}

# Post <text> in the task's Slack thread, when Slack is on and the task has one.
slack_mirror() {  # <id> <text>
  local id=$1 ts ch
  [ "$SLACK_ENABLED" = 1 ] || return 0
  ch=$(meta_get "$id" slack_channel); ts=$(meta_get "$id" slack_ts)
  [ -n "$ts" ] || return 0
  slack_post "$ch" "$ts" "$2" >/dev/null 2>&1 || warn "slack mirror failed for $id"
}

# A review bound to a thread in a shared channel (anything but a DM, whose ids
# start with D) is quiet: its status lines are internal, and coworkers read that
# thread. They go to the supervisor only, tagged so it knows nothing was posted;
# the supervisor posts one result line there after the user approves it.
slack_quiet() {  # <id>
  local ch
  [ "$(meta_get "$1" kind)" = review ] || return 1
  ch=$(meta_get "$1" slack_channel); [ -n "$ch" ] && [ -n "$(meta_get "$1" slack_ts)" ] || return 1
  case "$ch" in D*) return 1 ;; esac
}

# A review's decisions, results and answers also go to the owner's Slack DM (slack_dm_wanted,
# lib/slack.sh); the supervisor's line then says so, and it still relays them as usual.
forward_event() {  # <id> <state> <message> [follow-up 0|1]
  local id=$1 st=$2 msg=$3 followup=${4:-0} dm=''
  case "$st:$followup" in
    answer:1)
      slack_dm_answer "$id" "$msg" && dm="sent to the user's Slack DM" ;;
    needs-decision:*|done:*|blocked:*|failed:*|note:1)
      slack_dm_wanted "$id" && slack_dm_event "$id" "$st" "$msg" "$followup" && dm="sent to the user's Slack DM" ;;
  esac
  if slack_quiet "$id"; then
    sup_post "[$id] $st: $msg [quiet: not posted to the shared Slack thread $(meta_get "$id" slack_channel):$(meta_get "$id" slack_ts)${dm:+; $dm}]"
    return 0
  fi
  sup_post "[$id] $st: $msg${dm:+ [$dm]}"
  [ "$st" = answer ] && return 0   # Review answers use the DM route above.
  # Once minion has posted a task's final "finished" message, the worker's own
  # "done" line after it says nothing new, so it goes to the supervisor only.
  [ "$st" = done ] && [ "$(meta_get "$id" slack_final)" = 1 ] && return 0
  slack_dm_inline "$id" "$st" "$msg" "$followup" && return 0
  slack_mirror "$id" "$(slack_status_text "$id" "$st" "$msg")"
}

# minion's own Slack post when a PR of the task is merged, in place of the
# watcher's "merged" line and the worker's "done": which PR merged (number, the
# task's summary, full URL), then either that the task is closed (<finished> 1)
# or how many PRs remain.
slack_merged_text() {  # <id> <n> <finished 0|1>
  local id=$1 n=$2 url summary open planned unopened left=''
  url=$(pr_url "$id" "$n")
  summary=$(meta_get "$id" summary | task_summary 120) || summary=''
  if [ "$3" = 1 ]; then
    printf '*%s* finished: PR #%s merged%s. Task closed. <%s>' "$id" "${url##*/}" "${summary:+ ($summary)}" "$url"
    return 0
  fi
  open=$(prs_open "$id" | grep -c .)
  planned=$(meta_get "$id" prs_planned); unopened=$(( ${planned:-0} - $(pr_count "$id") ))
  [ "$open" -gt 0 ] && left="$open more PR$( [ "$open" = 1 ] || echo s) still open"
  [ "$unopened" -gt 0 ] && left="${left:+$left, and }$unopened more PR$( [ "$unopened" = 1 ] || echo s) still to open"
  printf '*%s*: PR #%s merged%s; %s. <%s>' "$id" "${url##*/}" "${summary:+ ($summary)}" "${left:-no other PRs open}" "$url"
}

record_pr() {  # <id> <report text>
  local id=$1 msg=$2 url n planned
  url=$(printf '%s' "$msg" | grep -oE 'https://github\.com/[^ ]+/pull/[0-9]+' | head -n 1)
  [ -n "$url" ] || return 0
  planned=$(printf '%s' "$msg" | sed -nE 's/.*part [0-9]+ of ([0-9]+).*/\1/p' | head -n 1)
  [ -n "$planned" ] && [ "$planned" -le "$MAX_PRS" ] && meta_set "$id" prs_planned "$planned"
  if n=$(pr_add "$id" "$url"); then
    meta_set "$id" pr "$url"
  else
    sup_post "[$id] watcher: not following $url: this task already has $MAX_PRS PRs, the limit for one task."
    worker_post "$id" "minion is not following $url: a task may have at most $MAX_PRS PRs. Fold the work into your existing PRs, or report needs-decision if it must be a separate change." watcher >/dev/null
  fi
}

parse_status_line() {  # <line> -> STATUS_STATE and STATUS_MESSAGE, or return 1
  local rest=${1#* }                 # drop epoch
  case "$rest" in *:*) ;; *) return 1 ;; esac
  STATUS_STATE=$(printf '%s' "${rest%%:*}" | tr -d ' ')
  STATUS_MESSAGE=${rest#*: }
  case "$STATUS_STATE" in working|paused|needs-decision|blocked|pr|ready|done|failed|answer) ;; *) STATUS_STATE=note ;; esac
}

handle_status_line() {  # <id> <line> [latest status 0|1]
  local id=$1 st msg kind previous approval followup=0 STATUS_STATE STATUS_MESSAGE
  parse_status_line "$2" || return 0
  st=$STATUS_STATE; msg=$STATUS_MESSAGE; kind=$(meta_get "$id" kind)
  if [ "$kind" = review ]; then
    if [ "$st" = done ] && review_decision_open "$id"; then
      if [ -z "$(meta_get "$id" legacy_review_answer)" ]; then
        log "review $id used the legacy template: treating done during an open decision as answer"
        meta_set "$id" legacy_review_answer 1
      fi
      st=answer
    fi
    case "$st" in
      answer) forward_event "$id" answer "$msg" 1; return ;;
      done|note)
        previous=$(meta_get "$id" state)
        case "$st:$previous" in
          done:*|note:done|note:working)
            if [ "$(meta_get "$id" review_done)" = 1 ]; then
              followup=1
            else
              [ "$previous" != done ] || followup=1
              if [ "$st" = done ]; then
                approval=$(review_auto_approval "$id" "${3:-1}")
                if [ -n "$approval" ]; then
                  meta_set "$id" review_approval "$approval"
                  msg="${msg%.}. $approval"
                fi
                meta_set "$id" review_done 1
              fi
            fi
            ;;
        esac
        ;;
    esac
  elif [ "$st" = answer ]; then
    st=note
  fi
  [ "$st" = note ] || meta_set "$id" state "$st"
  # A ship's PRs are recorded only from its own `pr:` / `ready:` reports, so a PR
  # mentioned in passing (e.g. "blocked: waiting for #123") is never mistaken for one.
  if [ "$kind" = ship ]; then case "$st" in pr|ready) record_pr "$id" "$msg" ;; esac; fi
  # Each question a review asks is numbered, so minion decide takes one answer per question.
  if [ "$st" = needs-decision ] && [ "$kind" = review ]; then
    if [ "$(meta_get "$id" review_auto_approve)" = true ]; then
      meta_set "$id" review_decision_seen 1
    fi
    case "$msg" in "review of "*) local seq; seq=$(meta_get "$id" dm_seq); meta_set "$id" dm_seq $(( ${seq:-0} + 1 )) ;; esac
  fi
  [ "$st" = working ] && return 0
  forward_event "$id" "$st" "$msg" "$followup"
}

watch_task() {  # <id>
  local id=$1 out header body alive hash unacked size off t rings last line remaining latest
  task_start_in_progress "$id" && return 0
  out=$(poll_task_remote "$id") || { log "poll failed for $id"; return 0; }
  header=$(printf '%s\n' "$out" | sed '/^---$/q')
  body=$(printf '%s\n' "$out" | sed '1,/^---$/d')
  alive=$(printf '%s\n' "$header" | sed -n 's/^ALIVE //p')
  hash=$(printf '%s\n' "$header" | sed -n 's/^HASH //p')
  unacked=$(printf '%s\n' "$header" | sed -n 's/^UNACKED //p')
  size=$(printf '%s\n' "$header" | sed -n 's/^SIZE //p')
  # A poll with no SIZE lost the worker's runtime directory to cleanup.
  [ -n "$size" ] || return 0
  [ "$(meta_get "$id" archived)" = 1 ] && return 0
  off=$(meta_get "$id" status_off); t=$(now)

  if [ "$size" -gt "${off:-0}" ]; then
    # Reviews already finished before review_done was recorded have a done
    # line in the mirror. Check before adding the new batch to that history.
    # Once a legacy answer is seen, mirrored done lines alone are ambiguous.
    if [ "$(meta_get "$id" kind)" = review ] && [ -z "$(meta_get "$id" review_done)" ] &&
       [ -z "$(meta_get "$id" legacy_review_answer)" ] &&
       grep -Eq '^[0-9]+ +done *:' "$TASKS_DIR/$id/status" 2>/dev/null; then
      meta_set "$id" review_done 1
    fi
    printf '%s\n' "$body" >> "$TASKS_DIR/$id/status"
    meta_set "$id" status_off "$size"
    remaining=$body
    while IFS= read -r line; do
      # A superseded result may no longer match the task's findings.json.
      latest=0
      case "$remaining" in
        *$'\n'*) remaining=${remaining#*$'\n'} ;;
        *) latest=1 ;;
      esac
      [ -z "$line" ] || handle_status_line "$id" "$line" "$latest"
    done <<EOF
$body
EOF
  fi

  [ "$SLACK_ENABLED" = 1 ] && slack_dm_retry "$id"
  local state; state=$(meta_get "$id" state)

  if [ "$alive" = 0 ]; then
    task_is_live "$id" || return 0
    local tries; tries=$(meta_get "$id" auto_resumes); tries=${tries:-0}
    if [ "$tries" -lt "$AUTO_RESUME_MAX" ]; then
      meta_set "$id" auto_resumes $((tries + 1))
      if ( cmd_resume "$id" ) >/dev/null 2>&1; then
        sup_post "[$id] watcher: the worker's session ended while the task was '$state'; restarted it with its earlier conversation."
      else
        sup_post "[$id] watcher: the worker's session ended while the task was '$state', and restarting it failed. Try: minion resume $id"
      fi
    elif [ -z "$(meta_get "$id" dead_alerted)" ]; then
      sup_post "[$id] watcher: the worker's session ended again while the task was '$state' (restarted $tries times already). Check it, then: minion resume $id"
      meta_set "$id" dead_alerted 1
    fi
    return 0
  fi

  # Re-ring unacknowledged inbox messages, then escalate once.
  if [ "${unacked:-0}" -gt 0 ] && [ "$(meta_get "$id" mode)" != headless ]; then
    rings=$(meta_get "$id" rings); rings=${rings:-0}; last=$(meta_get "$id" last_ring); last=${last:-0}
    if [ $((t - last)) -ge "$RERING_SECS" ]; then
      if [ "$rings" -lt "$RERING_MAX" ]; then
        worker_doorbell "$id" || true
        meta_set "$id" rings $((rings + 1)); meta_set "$id" last_ring "$t"
      elif [ "$rings" -eq "$RERING_MAX" ]; then
        sup_post "[$id] watcher: $unacked message(s) still unacknowledged after $RERING_MAX reminders; the worker may be stuck. Check with: minion peek $id"
        meta_set "$id" rings $((rings + 1))
      fi
    fi
  fi

  # Unchanged screen while supposedly working.
  if [ "$hash" != "$(meta_get "$id" pane_hash)" ]; then
    meta_set "$id" pane_hash "$hash"; meta_set "$id" pane_since "$t"
  elif [ "$state" = working ] && [ "$(meta_get "$id" stale_alerted)" != "$hash" ]; then
    local since; since=$(meta_get "$id" pane_since)
    if [ $((t - ${since:-t})) -ge "$STALE_SECS" ]; then
      sup_post "[$id] watcher: screen unchanged for $(( (t - since) / 60 )) min while working. Check with: minion peek $id"
      meta_set "$id" stale_alerted "$hash"
    fi
  fi

  babysit_task "$id"
}

# ---- babysit ----

# One line of PR facts, fields separated by "|" ("-" for empty):
#   state draft mergeable failing(sorted names, comma-joined) pending(0/1)
#   review comments reviews head head-branch base-branch ready(0/1) summary
pr_summary() {  # <url>
  gh pr view "$1" --json state,isDraft,mergeable,reviewDecision,headRefOid,headRefName,baseRefName,statusCheckRollup,comments,reviews 2>/dev/null | format_pr_summary
}

format_pr_summary() {  # GitHub PR JSON on stdin
  jq -r '
    def concl: (.conclusion // .state // "") | ascii_upcase;
    def done_: (.status // "COMPLETED") == "COMPLETED" and ((.state // "X") | ascii_upcase) != "PENDING" and ((.state // "X") | ascii_upcase) != "EXPECTED";
    def nz: if . == "" or . == null then "-" else . end;
    (.statusCheckRollup // []) as $c
    | ([$c[] | select(done_ and (concl | test("FAILURE|ERROR|CANCELLED|TIMED_OUT|ACTION_REQUIRED|STARTUP_FAILURE"))) | (.name // .context)] | unique) as $fail
    | ([$c[] | select(done_ | not)] | length) as $pend
    | ([$c[] | select(done_ and (concl | test("SUCCESS|NEUTRAL|SKIPPED")))] | length) as $ok
    | (.comments | length) as $nc | (.reviews | length) as $nr
    | [ .state, (.isDraft | tostring), (.mergeable | nz), ($fail | join(",") | nz), (if $pend > 0 then "1" else "0" end),
        (.reviewDecision | nz), ($nc | tostring), ($nr | tostring), (.headRefOid | nz), (.headRefName | nz), (.baseRefName | nz),
        (if .state == "OPEN" and (.isDraft | not) and .mergeable == "MERGEABLE" and ($fail | length) == 0 and $pend == 0 and .reviewDecision == "APPROVED" then "1" else "0" end),
        ("checks: \($ok) ok, \($fail | length) failing\(if ($fail | length) > 0 then " (" + ($fail | join(", ")) + ")" else "" end), \($pend) pending; review=\(if (.reviewDecision // "") == "" then "none" else .reviewDecision end); comments=\($nc) reviews=\($nr); head=\(.headRefOid[0:8])") ]
    | map(tostring | gsub("\\|"; "/")) | join("|")'
}

# Was <head> pushed by the worker itself? (its local <branch> is that commit)
own_push() {  # <id> <branch> <head>
  [ "$(host_run "$(meta_get "$1" host)" "$(meta_get "$1" worktree)" "$2" <<'EOF' 2>/dev/null
git -C "$1" rev-parse -q --verify "refs/heads/$2" 2>/dev/null
EOF
)" = "$3" ]
}

# Poll every open PR of a task, every BABYSIT_SECS.
babysit_task() {  # <id>
  local id=$1 t last n url
  [ "$(meta_get "$id" kind)" = ship ] || return 0
  [ "$(pr_count "$id")" -gt 0 ] || return 0
  prs_all_finished "$id" && return 0
  t=$(now); last=$(meta_get "$id" prs_checked)
  [ $((t - ${last:-0})) -ge "$BABYSIT_SECS" ] || return 0
  meta_set "$id" prs_checked "$t"
  for n in $(prs_open "$id"); do babysit_pr "$id" "$n"; done
  return 0
}

# One PR. Tells the worker only about changes it can act on: a check newly
# failing, a merge conflict appearing or clearing, new comments or reviews, the
# review decision or draft flag changing, commits pushed by someone else, and all
# checks passing (once per commit). Ignores GitHub reporting mergeability as
# UNKNOWN (it does while recomputing, e.g. after the base branch moves), and checks
# starting or finishing while nothing has failed. A merge also tells the worker
# which of its stacked PRs to rebase, and the task finishes when every PR of its
# plan is merged or closed.
babysit_pr() {  # <id> <n>
  local id=$1 n=$2 url line state draft mergeable fail pend review nc nr head hbranch bbranch ready human k label
  url=$(pr_url "$id" "$n"); k="pr${n}_"
  line=$(pr_summary "$url") || { log "babysit: cannot read $url"; return 0; }
  [ -n "$line" ] || return 0
  IFS='|' read -r state draft mergeable fail pend review nc nr head hbranch bbranch ready human <<EOF
$line
EOF
  label=$(pr_label "$id" "$n")
  # Only PRs from the task's own branches are followed (and can be merged with minion merge).
  if [ -z "$(meta_get "$id" "${k}branch")" ]; then
    if ! pr_is_own "$id" "$n" "$hbranch" "$head"; then
      meta_set "$id" "${k}state" FOREIGN; meta_set "$id" "${k}branch" "$hbranch"
      sup_post "[$id] watcher: not following $url: it comes from branch $hbranch, and its commits are not in this worker's worktree, so it is not this task's PR."
      worker_post "$id" "minion is not following $url: it comes from $hbranch, and its commits are not in your worktree, so it is not one of your PRs. Report only PRs you opened from your own branches." watcher >/dev/null
      return 0
    fi
    meta_set "$id" "${k}branch" "$hbranch"
  fi
  meta_set "$id" "${k}base" "$bbranch"

  case "$state" in
    MERGED) meta_set "$id" "${k}state" MERGED; pr_finished "$id" "$n" merged; return 0 ;;
    CLOSED) meta_set "$id" "${k}state" CLOSED; pr_finished "$id" "$n" closed; return 0 ;;
  esac

  # Mergeability: UNKNOWN keeps the last known answer.
  local conflict prev; prev=$(meta_get "$id" "${k}conflict")
  case "$mergeable" in CONFLICTING) conflict=1 ;; MERGEABLE) conflict=0 ;; *) conflict=${prev:-0} ;; esac
  meta_set "$id" "${k}conflict" "$conflict"

  local sig old first=0 changes='' p_draft p_conflict p_fail p_review p_nc p_nr
  sig="$draft|$conflict|$fail|$review|$nc|$nr"
  old=$(meta_get "$id" "${k}sig")
  [ "$(printf '%s' "$old" | awk -F'|' '{ print NF }')" = 6 ] || first=1   # first poll: just record
  if [ "$first" = 0 ] && [ "$sig" != "$old" ]; then
    IFS='|' read -r p_draft p_conflict p_fail p_review p_nc p_nr <<EOF
$old
EOF
    [ "$draft" != "$p_draft" ] && { [ "$draft" = false ] && changes="$changes; marked ready for review" || changes="$changes; converted to a draft"; }
    [ "$conflict" != "$p_conflict" ] && { [ "$conflict" = 1 ] && changes="$changes; now has merge conflicts with its base" || changes="$changes; merge conflicts resolved"; }
    # Only checks that started failing; failures clearing (e.g. checks rerunning) are not news.
    local newly; newly=$(awk -v cur="$fail" -v prev="$p_fail" 'BEGIN {
      n = split(prev, p, ","); for (i = 1; i <= n; i++) seen[p[i]] = 1
      m = split(cur, c, ","); out = ""
      for (i = 1; i <= m; i++) if (c[i] != "-" && !(c[i] in seen)) out = out (out == "" ? "" : ", ") c[i]
      print out }')
    [ -n "$newly" ] && changes="$changes; failing checks: $newly"
    [ "$review" != "$p_review" ] && changes="$changes; review decision is now $review"
    [ "$nc" -gt "${p_nc:-0}" ] 2>/dev/null && changes="$changes; $((nc - p_nc)) new comment(s)"
    [ "$nr" -gt "${p_nr:-0}" ] 2>/dev/null && changes="$changes; $((nr - p_nr)) new review(s)"
  fi
  meta_set "$id" "${k}sig" "$sig"

  # New commits: the worker's own pushes are not news to it.
  local p_head; p_head=$(meta_get "$id" "${k}head")
  if [ "$head" != "$p_head" ]; then
    meta_set "$id" "${k}head" "$head"
    if [ "$first" = 0 ] && [ -n "$p_head" ] && ! own_push "$id" "$hbranch" "$head"; then
      changes="$changes; new commits pushed by someone else (head ${head:0:8})"
    fi
  fi
  # All checks passed: once per commit.
  if [ "$fail" = - ] && [ "$pend" = 0 ] && [ "$(meta_get "$id" "${k}green")" != "$head" ]; then
    meta_set "$id" "${k}green" "$head"
    [ "$first" = 1 ] || changes="$changes; all checks passed"
  fi

  if [ -n "$changes" ]; then
    worker_post "$id" "babysit: $label changed: ${changes#; }. Now: $human. Act on it per the babysit rules in your brief, then end your turn." watcher >/dev/null
  fi
  if [ "$ready" = 1 ] && [ "$(meta_get "$id" "${k}ready")" != "$head" ]; then
    meta_set "$id" "${k}ready" "$head"
    local below; below=$(pr_for_branch "$id" "$bbranch")
    if [ -n "$below" ]; then
      sup_post "[$id] watcher: $label is green and approved, but it is stacked on PR $below, which must be merged first."
    else
      sup_post "[$id] watcher: $label is ready to merge (green, approved, no conflicts). Ask the user about this PR; merge only with their explicit word: minion merge $id --pr $n --approved \"<their words>\"."
    fi
  fi
}

# A PR was merged or closed: tell the supervisor; tell the worker which stacked
# PRs now need rebasing, and whether the task is finished.
pr_finished() {  # <id> <n> <merged|closed>
  local id=$1 n=$2 how=$3 label branch m restack='' rest
  label=$(pr_label "$id" "$n"); branch=$(meta_get "$id" "pr${n}_branch")
  # A merge reaches Slack as one post from minion (slack_merged_text, below), not as this line.
  if [ "$how" = merged ]; then sup_post "[$id] merged: $label was merged"
  else forward_event "$id" "$how" "$label was $how without merging"; fi
  for m in $(prs_open "$id"); do
    [ "$(meta_get "$id" "pr${m}_base")" = "$branch" ] || continue
    restack="$restack PR $m ($(pr_url "$id" "$m")) is stacked on it: rebase its branch $(meta_get "$id" "pr${m}_branch") onto origin/$(meta_get "$id" base), push with --force-with-lease, and point the PR at $(meta_get "$id" base) (gh pr edit <url> --base $(meta_get "$id" base)) if GitHub has not already."
  done
  if prs_all_finished "$id" && ! prs_plan_incomplete "$id"; then
    if [ -n "$(task_prs "$id" | while read -r m _; do [ "$(meta_get "$id" "pr${m}_state")" = MERGED ] && echo y; done)" ]; then
      meta_set "$id" state merged
    else
      meta_set "$id" state closed
    fi
    if [ "$how" = merged ]; then slack_mirror "$id" "$(slack_merged_text "$id" "$n" 1)"; meta_set "$id" slack_final 1; fi
    worker_post "$id" "babysit: $label was $how, and every PR of this task is now merged or closed. Report done and stop." watcher >/dev/null 2>&1
    return 0
  fi
  rest=''
  if [ -z "$(prs_open "$id")" ]; then
    rest=" None of your reported PRs are open; your plan has $(meta_get "$id" prs_planned) PRs, so open the next one and report it."
  fi
  if [ "$how" = merged ]; then
    slack_mirror "$id" "$(slack_merged_text "$id" "$n" 0)"
    worker_post "$id" "babysit: $label was merged.${restack}${rest} Then end your turn." watcher >/dev/null 2>&1
  else
    worker_post "$id" "babysit: $label was closed without merging. Do not reopen it; if that changes your plan, report needs-decision.${restack}${rest}" watcher >/dev/null 2>&1
  fi
}

# ---- main loop ----

watch_once() {
  local id state
  for id in $(task_ids); do
    [ "$(meta_get "$id" archived)" = 1 ] && continue
    state=$(meta_get "$id" state)
    case "$state" in closed) continue ;; esac
    watch_task "$id"
  done
  # Ring the supervisor for any message newer than the last ring; re-ring stale unread ones.
  local newest last=0 t
  newest=$(sup_unread | tail -n 1)
  if [ -n "$newest" ]; then
    t=$(now); newest=$(basename "$newest"); newest=${newest%%-*}
    [ -f "$STATE_DIR/sup.lastring" ] && last=$(cat "$STATE_DIR/sup.lastring")
    if [ "$newest" -ge "$last" ] || [ $((t - last)) -ge "$RERING_SECS" ]; then
      # Recording t (not t+1) prefers a rare duplicate ring over missing a same-second message.
      # A ring held off while the user types is not recorded, so the next round tries again.
      if sup_doorbell; then echo "$t" > "$STATE_DIR/sup.lastring"; fi
    fi
  fi
}

cmd_watch() {
  [ "${1:-}" = --once ] && { watch_once; return; }
  need jq
  mkdir -p "$STATE_DIR"
  echo "minion watcher: polling every ${POLL_SECS}s (Ctrl-C to stop)"
  while :; do
    watch_once 2>>"$STATE_DIR/watch.err" || log "watch round failed"
    sleep "$POLL_SECS"
  done
}
