# shellcheck shell=bash
# A ship task's PRs. One worker may split its task into up to MAX_PRS PRs, stacked
# (each builds on the one before) or independent (each against the base branch).
#
# tasks/<id>/prs lists them in the order the worker reported them: "<n> <url>".
# Per-PR facts live in the task record under a pr<n>_ prefix:
#   pr<n>_branch, pr<n>_base   head and base branch, as GitHub reports them
#   pr<n>_state                OPEN | MERGED | CLOSED | FOREIGN (not from this task's branches)
#   pr<n>_sig, _conflict, _head, _green, _ready   the watcher's change tracking
#   pr<n>_merge_approved(_at)  the user's approval, recorded by minion merge
# prs_planned=<n>: how many PRs the worker's approved plan has ("pr: <url> (part 2 of 3)").
# meta pr= keeps the most recently reported PR, for older readers.
#
# Branches: the first PR comes from minion/<id>, later ones from minion/<id>.2 ...
# (ids never contain ".", so these cannot collide with another task's branches).

prs_file() { printf '%s/%s/prs' "$TASKS_DIR" "$1"; }

task_prs() {  # <id> -> "<n> <url>" lines (an older single pr= record becomes PR 1)
  local f pr; f=$(prs_file "$1")
  if [ ! -s "$f" ]; then
    pr=$(meta_get "$1" pr)
    [ -n "$pr" ] && [ -d "$TASKS_DIR/$1" ] && printf '1 %s\n' "$pr" > "$f"
  fi
  [ -f "$f" ] && cat "$f"
  return 0
}

pr_count() { task_prs "$1" | grep -c . ; }
pr_url() { task_prs "$1" | awk -v n="$2" '$1 == n { print $2; exit }'; }
pr_num_for() { task_prs "$1" | awk -v u="$2" '$2 == u { print $1; exit }'; }  # <id> <url>

# A task's own branches: minion/<id> and minion/<id>.<n>.
task_branch_ok() {  # <id> <branch>
  local b; b=$(meta_get "$1" branch)
  case "$2" in "$b") return 0 ;; "$b".[0-9]*) case "${2#"$b".}" in *[!0-9]*) return 1 ;; esac; return 0 ;; esac
  return 1
}

# Is a PR the task's own? Its branch is one of the task's (minion/<id>, minion/<id>.<n>),
# or it was already accepted under another name (pr<n>_branch with a state other
# than FOREIGN), or its head commit is the worker's own work: reachable from the
# worktree's HEAD or one of the task's local branches. The last case covers tasks
# that push under a project's own naming (e.g. <user>/<ticket>).
pr_is_own() {  # <id> <n> <head branch> <head sha>
  local id=$1 n=$2 b=$3 sha=$4
  task_branch_ok "$id" "$b" && return 0
  if [ "$(meta_get "$id" "pr${n}_branch")" = "$b" ]; then
    case "$(meta_get "$id" "pr${n}_state")" in FOREIGN) ;; *) return 0 ;; esac
  fi
  [ -n "$sha" ] && [ "$sha" != - ] || return 1
  [ "$(host_run "$(meta_get "$id" host)" "$(meta_get "$id" worktree)" "$(meta_get "$id" branch)" "$sha" <<'EOF' 2>/dev/null
wt=$1 main=$2 sha=$3
[ -d "$wt" ] || exit 0
for ref in HEAD $(git -C "$wt" for-each-ref --format='%(refname)' "refs/heads/$main" "refs/heads/$main.*"); do
  git -C "$wt" merge-base --is-ancestor "$sha" "$ref" 2>/dev/null && { echo own; exit 0; }
done
EOF
)" = own ]
}

# Record a PR the worker reported. Prints its number; fails past MAX_PRS.
pr_add() {  # <id> <url>
  local id=$1 url=$2 n
  n=$(pr_num_for "$id" "$url"); [ -n "$n" ] && { echo "$n"; return 0; }
  n=$(( $(pr_count "$id") + 1 ))
  [ "$n" -le "$MAX_PRS" ] || return 1
  printf '%s %s\n' "$n" "$url" >> "$(prs_file "$id")"
  meta_set "$id" "pr${n}_state" OPEN
  echo "$n"
}

pr_label() {  # <id> <n> -> "PR 2 (url)" for a multi-PR task, else the url
  if [ "$(pr_count "$1")" -gt 1 ] || [ "$(meta_get "$1" prs_planned)" -gt 1 ] 2>/dev/null; then
    printf 'PR %s (%s)' "$2" "$(pr_url "$1" "$2")"
  else
    pr_url "$1" "$2"
  fi
}

# Which PR comes from <branch>, if any.
pr_for_branch() {  # <id> <branch>
  local n url
  while read -r n url; do
    [ "$(meta_get "$1" "pr${n}_branch")" = "$2" ] && { echo "$n"; return 0; }
  done <<EOF
$(task_prs "$1")
EOF
  return 1
}

# Open PRs, as numbers; and whether every PR is finished (merged/closed/foreign).
prs_open() { local n url; task_prs "$1" | while read -r n url; do case "$(meta_get "$1" "pr${n}_state")" in MERGED|CLOSED|FOREIGN) ;; *) echo "$n" ;; esac; done; }
prs_all_finished() { [ "$(pr_count "$1")" -gt 0 ] && [ -z "$(prs_open "$1")" ]; }
# Fewer PRs reported than the approved plan has.
prs_plan_incomplete() { local p; p=$(meta_get "$1" prs_planned); [ "$(pr_count "$1")" -lt "${p:-0}" ]; }

prs_summary() {  # <id> -> "3 PRs: 1 merged, 2 open" (or the single url)
  local id=$1 n url st m=0 c=0 o=0 total
  total=$(pr_count "$id")
  [ "$total" -gt 1 ] || { pr_url "$id" 1; return; }
  while read -r n url; do
    st=$(meta_get "$id" "pr${n}_state")
    case "$st" in MERGED) m=$((m + 1)) ;; CLOSED|FOREIGN) c=$((c + 1)) ;; *) o=$((o + 1)) ;; esac
  done <<EOF
$(task_prs "$id")
EOF
  printf '%s PRs: %s merged, %s open' "$total" "$m" "$o"
  [ "$c" = 0 ] || printf ', %s closed' "$c"
  printf '\n'
}

prs_json() {  # <id> -> [{n,url,state,branch,base}]
  local id=$1 n url
  task_prs "$id" | while read -r n url; do
    jq -cn --argjson n "$n" --arg url "$url" --arg state "$(meta_get "$id" "pr${n}_state")" \
      --arg branch "$(meta_get "$id" "pr${n}_branch")" --arg base "$(meta_get "$id" "pr${n}_base")" \
      '{n: $n, url: $url, state: $state, branch: $branch, base: $base}'
  done | jq -sc .
}
