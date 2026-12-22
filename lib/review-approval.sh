# shellcheck shell=bash

# Called only for the first completion, with the task still in its prior state.
# Keep project authorization and the assessed head separate from worker data.
review_auto_approval() {  # <id> <latest status 0|1>
  local id=$1 project pr head findings
  [ "$(meta_get "$id" review_auto_approve)" = true ] || return 0
  if [ "$2" != 1 ]; then
    echo "GitHub approval skipped because a newer review update arrived"
    return
  fi
  project=$(meta_get "$id" project)
  pr=$(meta_get "$id" review_pr)
  if ! project_load "$project" || [ "$P_REVIEW_AUTO_APPROVE" != true ] ||
     [ "$(gh_repo_of "$P_URL")" != "$(gh_repo_of "$pr")" ]; then
    echo "GitHub approval skipped because the project is no longer opted in for this PR"
    return
  fi
  if [ "$(meta_get "$id" state)" = needs-decision ] || [ -n "$(meta_get "$id" dm_seq)" ] ||
     [ "$(meta_get "$id" review_decision_seen)" = 1 ] ||
     [ "$(meta_get "$id" legacy_review_answer)" = 1 ]; then
    echo "GitHub approval skipped because the review needed a user decision"
    return
  fi
  head=$(meta_get "$id" review_head)
  if ! findings=$(review_findings "$id" require-report) ||
     ! jq -e --arg pr "$pr" --arg head "$head" '.pr == $pr and .head == $head
       and (.risk == "LOW" or .risk == "MEDIUM" or .risk == "HIGH")
       and (.posted | type) == "array"' >/dev/null <<< "$findings"; then
    echo "GitHub approval skipped because the findings could not be verified for the reviewed commit"
    return
  fi
  if ! jq -e '.risk == "LOW"' >/dev/null <<< "$findings"; then
    echo "GitHub approval skipped because the review risk was above LOW"
    return
  fi
  # A private finding can still block approval. Legacy reports predate the flag.
  if ! jq -e --arg report "$(meta_get "$id" review_report)" '
      all(.findings[];
        (.sev == "LOW" or .sev == "NIT")
        and (.blocking == false or ($report != "1" and (has("blocking") | not)))
        and (.action == "already_raised" or
             (if $report == "1" then .action == "report_only" else .action == "skipped" end)))
      and (.posted | length) == 0' >/dev/null <<< "$findings"; then
    echo "GitHub approval skipped because the review has blocking findings or a decision"
    return
  fi
  python3 "$MINION_ROOT/lib/review-approval.py" "$pr" "$head" "$STATE_DIR" ||
    echo "GitHub approval skipped because eligibility could not be verified"
}
