# shellcheck shell=bash
# Task lifecycle: spawn, status, peek, attach, report, merge, done.

# Replace {{KEY}} with $TPL_KEY (multi-line safe) in a template file.
render_tpl() {  # <file>
  awk '{
    line = $0; out = ""
    while (match(line, /[{][{][A-Z_]+[}][}]/)) {
      k = substr(line, RSTART + 2, RLENGTH - 4)
      out = out substr(line, 1, RSTART - 1) ENVIRON["TPL_" k]
      line = substr(line, RSTART + RLENGTH)
    }
    print out line
  }' "$1"
}

# ---- projects.conf: <name> <url> [host|-] [base|-] [agent=..] [model=..] [clone=..] [review=..] [pr-skill=..] [report-skill=..] [review-auto-approve=..] ----
# clone=<path>: an existing checkout on the host to add worktrees from, instead of
# minion's own clone in <host root>/projects/<name>. "~/" means the host's home.
# review=<skill>: the review skill for review tasks (none = the built-in review).
# pr-skill=<skill>: the PR-writing skill for ship tasks (none = built-in).
# report-skill=<skill>: the report-writing skill for research tasks (none = built-in).
project_load() {  # <name> -> sets P_URL P_HOST P_BASE P_AGENT P_MODEL P_CLONE P_REVIEW P_PR_SKILL P_REPORT_SKILL P_REVIEW_AUTO_APPROVE
  local line tok n=0
  P_URL='' P_HOST='' P_BASE='' P_AGENT='' P_MODEL='' P_CLONE='' P_REVIEW='' P_PR_SKILL='' P_REPORT_SKILL='' P_REVIEW_AUTO_APPROVE=false
  line=$(conf_lookup "$MINION_HOME/projects.conf" "$1") || return 1
  for tok in $line; do
    case "$tok" in
      agent=*) P_AGENT=${tok#agent=} ;;
      model=*) P_MODEL=${tok#model=} ;;
      clone=*) P_CLONE=${tok#clone=} ;;
      review=*) P_REVIEW=${tok#review=} ;;
      pr-skill=*) P_PR_SKILL=${tok#pr-skill=} ;;
      report-skill=*) P_REPORT_SKILL=${tok#report-skill=} ;;
      review-auto-approve=*) P_REVIEW_AUTO_APPROVE=${tok#review-auto-approve=} ;;
      *) n=$((n + 1)); [ "$tok" = - ] && continue
         case $n in 1) P_URL=$tok ;; 2) P_HOST=$tok ;; 3) P_BASE=$tok ;; esac ;;
    esac
  done
  [ -n "$P_URL" ]
}

# owner/repo of a GitHub git URL or PR URL, lowercase; empty if it is not on GitHub.
gh_repo_of() {  # <git url or PR url>
  printf '%s' "$1" | sed -nE 's#^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)([^/]+/[^/]+).*#\2#p' \
    | sed -E 's#/pull/.*##; s#\.git$##' | tr 'A-Z' 'a-z'
}

# A task's summary for the UIs: one line, whitespace and control characters
# collapsed, at most <max> characters. With "sentence", it is cut at the last
# sentence end that fits (if one does past the first third), else at a word,
# with "…" when text was cut. Reads the text on stdin.
task_summary() {  # <max> [sentence]
  jq -Rrs --argjson max "$1" --arg mode "${2:-}" '
    gsub("[[:cntrl:]\\s]+"; " ") | sub("^ +"; "") | sub(" +$"; "")
    | if length <= $max then .
      else .[0:$max] as $cut
        | ([$cut | match("[.!?](?= )"; "g") | .offset] | last) as $end
        | if $mode == "sentence" and $end != null and $end >= ($max / 3) then $cut[0:$end + 1]
          else ($cut | sub(" [^ ]*$"; "") | sub("[ ,;:]+$"; "")) + "…" end
      end'
}

valid_skill_name() { case "$1" in ''|[!a-z0-9]*|*[!a-z0-9-]*) return 1 ;; *) return 0 ;; esac; }

task_is_live() {  # <id>
  [ "$(meta_get "$1" archived)" != 1 ] && meta_get "$1" state | grep -qE "$LIVE_STATES_RE"
}

# The local spawn command still owns the first launch. Its record is already
# visible while the brief and runner are being copied and before tmux exists.
task_start_in_progress() {  # <id>
  local pid
  [ "$(meta_get "$1" state)" = starting ] || return 1
  pid=$(meta_get "$1" spawn_pid)
  case "$pid" in ''|0|*[!0-9]*) return 1 ;; esac
  kill -0 "$pid" 2>/dev/null
}

live_worker_count() {
  local id n=0
  for id in $(task_ids); do task_is_live "$id" && n=$((n + 1)); done
  echo "$n"
}

# Start (or restart) a worker's tmux session on its host.
# mode=fresh: new conversation with the brief. mode=auto: resume the earlier
# conversation if the host has one, else start fresh.
start_worker_session() {  # <id> <fresh|auto>
  local id=$1 mode=$2 agent uuid model tdir wt cmd fresh_p resume_p
  agent=$(meta_get "$id" agent); uuid=$(meta_get "$id" session_uuid); model=$(meta_get "$id" model)
  tdir=$(meta_get "$id" task_dir); wt=$(meta_get "$id" worktree)
  fresh_p="Read $tdir/brief.md and follow it exactly. It is your complete task."
  resume_p="minion restarted your session. Re-read $tdir/brief.md, handle any files left in $tdir/inbox/, and continue where you left off."
  # Review workers may post to their PR without the auto-mode classifier's say (see _review_allow).
  local AGENT_REVIEW_PR='' AGENT_TASK_DIR=''
  if [ "$(meta_get "$id" kind)" = review ]; then AGENT_REVIEW_PR=$(meta_get "$id" review_pr) AGENT_TASK_DIR=$tdir; fi
  if [ "$(meta_get "$id" mode)" = headless ]; then
    # The runner and its settings live in the task folder on the worker's host.
    host_write "$(meta_get "$id" host)" "$tdir/runner.sh" < "$MINION_ROOT/lib/host-runner.sh" || return 1
    host_write "$(meta_get "$id" host)" "$tdir/render.sh" < "$MINION_ROOT/lib/render.sh" || return 1
    host_write "$(meta_get "$id" host)" "$tdir/usage.sh" < "$MINION_ROOT/lib/usage.sh" || return 1
    agent_headless_env "$agent" "$uuid" "$model" "$fresh_p" "$tdir/brief.md" | host_write "$(meta_get "$id" host)" "$tdir/runner.env" || return 1
    cmd="bash $(rq "$tdir/runner.sh") $(rq "$tdir"); printf '\\n[minion] runner exited. Restart it: minion resume %s\\n' $id; exec bash -l"
  else
    local AGENT_BRIEF_FILE="$tdir/brief.md"   # standing instructions for an interactive worker too
    cmd=$(agent_start_cmd "$mode" "$agent" "$uuid" "$model" "$fresh_p" "$resume_p")
    cmd="$cmd; printf '\\n[minion] agent exited. To resume: %s\\n' $(rq "$(agent_resume_cmd "$agent" "$uuid" "$model")"); exec bash -l"
  fi
  agent_trust "$(meta_get "$id" host)" "$agent" "$wt"
  host_run "$(meta_get "$id" host)" "minion-$id" "$wt" "$tdir" "$cmd" "$(tmux_session "minion-$id")" <<'EOF'
[ -d "$2" ] || { echo "worktree $2 is gone" >&2; exit 4; }
tmux has-session -t "$5" 2>/dev/null && exit 0
tmux new-session -d -s "$1" -c "$2" -e "MINION_TASK_DIR=$3" -x 220 -y 50 "$4"
EOF
}

# Restart a worker whose session is gone, resuming its conversation.
cmd_resume() {  # <id> [--fresh]
  local id=${1:-} mode=auto
  [ "${2:-}" = --fresh ] && mode=fresh
  task_exists "$id" || die "usage: minion resume <id> [--fresh]"
  [ "$(meta_get "$id" archived)" = 1 ] && die "$id was cleaned up"
  if host_tmux_alive "$(meta_get "$id" host)" "minion-$id"; then echo "$id is already running"; return 0; fi
  if [ "$mode" = fresh ] && [ "$(meta_get "$id" mode)" = headless ]; then
    meta_set "$id" session_uuid "$(new_uuid)"
    host_run "$(meta_get "$id" host)" "$(meta_get "$id" task_dir)" <<'EOF'
rm -f "$1/hl.started" "$1/hl.sid" "$1/hl.turn" "$1/takeover"
EOF
  fi
  start_worker_session "$id" "$mode" || die "could not restart $id"
  meta_set "$id" dead_alerted ''
  meta_set "$id" resumed_at "$(now)"
  log "resumed $id ($mode)"
  echo "restarted $id ($mode)"
}

cmd_spawn() {
  local id='' kind=ship project='' host='' agent='' model='' base='' task='' wmode='' pr_url='' rskill='' rskill_flag=0 pskill='' pskill_flag=0 report_skill='' report_skill_flag=0 summary= slack_thread='' review_report=0
  id=${1:-}; shift || true
  while [ $# -gt 0 ]; do
    case "$1" in
      --kind) kind=$2; shift 2 ;;
      --project) project=$2; shift 2 ;;
      --host) host=$2; shift 2 ;;
      --agent) agent=$2; shift 2 ;;
      --model) model=$2; shift 2 ;;
      --mode) wmode=$2; shift 2 ;;
      --base) base=$2; shift 2 ;;
      --task) task=$2; shift 2 ;;
      --task-file) task=$(cat "$2") || die "cannot read $2"; shift 2 ;;
      --summary) summary=$2; shift 2 ;;
      --pr) pr_url=$2; shift 2 ;;
      --slack-thread) [ $# -ge 2 ] || die "--slack-thread requires a channel and timestamp"; slack_thread=$2; shift 2 ;;
      --review-skill) rskill=$2; rskill_flag=1; shift 2 ;;
      --pr-skill) [ $# -ge 2 ] || die "--pr-skill requires a skill name or none"; pskill=$2; pskill_flag=1; shift 2 ;;
      --report-skill) [ $# -ge 2 ] || die "--report-skill requires a skill name or none"; report_skill=$2; report_skill_flag=1; shift 2 ;;
      *) die "spawn: unknown option $1" ;;
    esac
  done
  valid_id "$id" || die "usage: minion spawn <id> --kind ship|research|review --project <name> --task <text> [--summary <text>] [--pr <url>] [--slack-thread <channel>:<thread_ts>] [--review-skill <name>|none] [--pr-skill <name>|none] [--report-skill <name>|none] [--host h] [--agent a] [--model m] [--base b]  (id: lowercase letters, digits, dashes)"
  [ "$id" = supervisor ] && die "'supervisor' is reserved"
  task_exists "$id" && die "task $id already exists"
  case "$kind" in ship|research|review) ;; *) die "--kind must be ship, research or review" ;; esac
  if [ "$kind" = review ]; then
    [ -n "$pr_url" ] || die "--kind review needs --pr <https://github.com/<owner>/<repo>/pull/<n>>"
    [ -z "$base" ] || die "--base does not apply to a review; it uses the PR's base branch"
    [ -n "$task" ] || task="Review this PR."
    if [ -n "$slack_thread" ]; then
      [ "$SLACK_ENABLED" = 1 ] || die "--slack-thread requires Slack to be enabled"
      printf '%s' "$slack_thread" | LC_ALL=C grep -Eq '^[A-Z0-9]+:[0-9]+\.[0-9]+$' &&
        [[ "$slack_thread" != *$'\n'* ]] || die "--slack-thread must be <channel>:<thread_ts>"
    fi
    if [ "$SLACK_ENABLED" = 1 ] && { [ -n "$slack_thread" ] || slack_review_dm_configured; }; then
      review_report=1
    fi
  else
    [ -z "$pr_url" ] || die "--pr is only for --kind review"
    [ -z "$slack_thread" ] || die "--slack-thread is only for --kind review"
    [ "$rskill_flag" = 0 ] || die "--review-skill is only for --kind review"
  fi
  [ "$kind" = ship ] || [ "$pskill_flag" = 0 ] || die "--pr-skill is only for --kind ship"
  [ "$kind" = research ] || [ "$report_skill_flag" = 0 ] || die "--report-skill is only for --kind research"
  [ -n "$task" ] || die "--task or --task-file is required"
  [ -n "$project" ] || die "--project is required (see: minion projects)"
  # The summary the UIs show, set once here and never changed: the flag's text,
  # else the start of the task text.
  summary=$(printf '%s' "$summary" | task_summary 400) || die "jq failed on --summary"
  [ -n "$summary" ] || summary=$(printf '%s' "$task" | task_summary 300 sentence) || die "jq failed on the task text"

  project_load "$project" || die "unknown project '$project' (minion project add <name> <git-url> ...)"
  local pr_num='' skill='' skill_flag=0 skill_dir='' skill_label=''
  # A spawn flag overrides the project, then config. Empty and "none" use the built-in workflow.
  case "$kind" in
    review)
      if [ "$rskill_flag" = 0 ]; then rskill=${P_REVIEW:-${REVIEW_SKILL:-}}; fi
      skill=$rskill skill_flag=$rskill_flag skill_dir=review-skill skill_label=review ;;
    ship)
      if [ "$pskill_flag" = 0 ]; then pskill=${P_PR_SKILL:-${PR_SKILL:-}}; fi
      skill=$pskill skill_flag=$pskill_flag skill_dir=pr-skill skill_label=PR-writing ;;
    research)
      if [ "$report_skill_flag" = 0 ]; then report_skill=${P_REPORT_SKILL:-${REPORT_SKILL:-}}; fi
      skill=$report_skill skill_flag=$report_skill_flag skill_dir=report-skill skill_label=report-writing ;;
  esac
  [ "$skill" = none ] && skill=''
  [ -z "$skill" ] || valid_skill_name "$skill" || die "bad $skill_label skill name $skill"
  if [ "$kind" = review ]; then
    case "$pr_url" in *$'\n'*) die "--pr must be a full GitHub PR URL" ;; esac
    printf '%s\n' "$pr_url" | grep -qE '^https://github\.com/[^/]+/[^/]+/pull/[0-9]+/?$' || die "--pr must be a full GitHub PR URL"
    pr_url=${pr_url%/}
    pr_num=${pr_url##*/}
    local pr_repo proj_repo live st
    pr_repo=$(gh_repo_of "$pr_url"); proj_repo=$(gh_repo_of "$P_URL")
    [ "$pr_repo" = "$proj_repo" ] || die "$pr_url is in $pr_repo, but project $project is ${proj_repo:-$P_URL}"
    need gh
    live=$(gh pr view "$pr_url" --json state,baseRefName -q '[.state, .baseRefName] | join(" ")' 2>&1) \
      || die "cannot read $pr_url: $live"
    read -r st base <<EOF
$live
EOF
    case "$st" in OPEN|MERGED) ;; *) die "$pr_url is $st; only open or merged PRs can be reviewed" ;; esac
    [ -n "$base" ] || die "cannot read $pr_url: no base branch"
  fi
  host=${host:-${P_HOST:-local}}
  base=${base:-$P_BASE}
  # Agent and model: spawn flag, then the project's default, then config.
  # A model default only applies when its agent is the one chosen.
  # Where each came from is recorded (agent_from, model_from) for the UIs' facts.
  local def_agent=${P_AGENT:-$WORKER_AGENT} agent_from=flag model_from=flag
  if [ -z "$agent" ]; then
    agent=$def_agent
    if [ -n "$P_AGENT" ]; then agent_from=project; else agent_from=config; fi
  fi
  agent_valid "$agent" || die "unknown agent '$agent' (claude, codex)"
  if [ -z "$model" ]; then
    model_from=default
    if [ -n "$P_MODEL" ] && [ "$agent" = "$def_agent" ]; then model=$P_MODEL; model_from=project
    elif [ "$agent" = "$WORKER_AGENT" ]; then model=$WORKER_MODEL; [ -z "$model" ] || model_from=config
    fi
  fi
  wmode=${wmode:-$WORKER_MODE}
  case "$wmode" in headless|interactive) ;; *) die "--mode must be headless or interactive" ;; esac
  host_transport "$host" >/dev/null
  local live; live=$(live_worker_count)
  if [ "$live" -ge "$MAX_WORKERS" ]; then
    warn "at capacity: $live of $MAX_WORKERS workers are active (minion status). Finish or clean up one first, or raise MAX_WORKERS."
    exit 75
  fi

  local root branch wt tdir uuid session out rc
  root=$(host_root "$host")
  branch="minion/$id"; wt="$root/worktrees/$id"; tdir="$root/tasks/$id"
  session="minion-$id"; uuid=$(new_uuid)

  echo "preparing $project on $host..."
  out=$(host_run "$host" "$root" "$project" "$P_URL" "$base" "$id" "$branch" "$P_CLONE" "$pr_num" "$skill" "$skill_flag" "$skill_dir" <<'EOF'
set -e
root=$1 name=$2 url=$3 base=$4 id=$5 branch=$6 clone=$7 pr=$8 skill=$9 skill_flag=${10} skill_dir=${11}
mkdir -p "$root/projects" "$root/worktrees" "$root/tasks/$id/inbox/handled"
if [ -n "$clone" ]; then
  # The user's own checkout: never clone into it, only fetch and add a worktree.
  # (pattern) with both parens: bash 3.2 misreads a bare ) inside $( ).
  case "$clone" in ("~") clone=$HOME ;; ("~/"*) clone="$HOME/${clone#\~/}" ;; esac
  [ -d "$clone/.git" ] || { echo "no git checkout at $clone (the project's clone= setting)" >&2; exit 5; }
  clone=$(cd "$clone" && pwd -P)
else
  clone="$root/projects/$name"
  if [ ! -d "$clone/.git" ]; then git clone -q "$url" "$clone" >&2; fi
fi
git -C "$clone" fetch -q origin >&2
if [ -z "$base" ]; then
  base=$(git -C "$clone" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')
  [ -n "$base" ] || base=main
fi
wt="$root/worktrees/$id"
if [ -e "$wt" ]; then echo "worktree already exists: $wt" >&2; exit 4; fi
# Resolve skills before creating the worktree. Copy from the worker's own
# skill folders or the fetched base, so worktree edits cannot change the skill.
src=builtin
if [ -n "$skill_dir" ]; then
  dest="$root/tasks/$id/$skill_dir"
  tmp="$root/tasks/$id/.skill"
  rm -rf "$dest" "$tmp"
  if [ -n "$skill" ]; then
    for d in "$HOME/.claude/skills/$skill" "$HOME/.agents/skills/$skill"; do
      if [ -f "$d/SKILL.md" ]; then cp -RL "$d" "$dest"; src=user; break; fi
    done
    ref="refs/remotes/origin/$base"
    path=".claude/skills/$skill"
    if [ "$src" = builtin ] && git -C "$clone" cat-file -e "$ref:$path/SKILL.md" 2>/dev/null; then
      mkdir -p "$tmp"
      (set -o pipefail; git -C "$clone" archive "$ref" "$path" | tar -x -C "$tmp")
      if [ "$skill_dir" = pr-skill ] || [ "$skill_dir" = report-skill ]; then
        links=$(find "$tmp/$path" -type l -print)
        if [ ! -f "$tmp/$path/SKILL.md" ] || [ -n "$links" ]; then
          rm -rf "$tmp"
          printf '%s\n' "$base"
          exit 7
        fi
      fi
      mv "$tmp/$path" "$dest"; rm -rf "$tmp"; src=project
    fi
    if [ "$src" = builtin ] && [ "$skill_flag" = 1 ]; then
      printf '%s\n' "$base"
      exit 6
    fi
  fi
fi
if [ -n "$pr" ]; then
  git -C "$clone" fetch -q origin "+refs/pull/$pr/head:refs/heads/$branch" >&2
  git -C "$clone" worktree add -q "$wt" "$branch" >&2
else
  git -C "$clone" worktree add -q -b "$branch" "$wt" "origin/$base" >&2
fi
: > "$root/tasks/$id/status"
printf '%s\n%s\n%s\n%s\n%s\n' "$base" "$(cd "$root" && pwd -P)" "$clone" "$(git -C "$wt" rev-parse HEAD)" "$src"
EOF
) && rc=0 || rc=$?
  [ "$rc" = 6 ] && die "$skill_label skill $skill not found on $host (looked in ~/.claude/skills, ~/.agents/skills, and .claude/skills on origin/$out)"
  [ "$rc" = 7 ] && die "$skill_label skill $skill on origin/$out must contain a regular SKILL.md and have no symlinks"
  [ "$rc" = 0 ] || die "could not prepare the worktree on $host"
  # Use the physical root so paths match what `git rev-parse` reports (macOS /var -> /private/var).
  local clone head src
  base=$(printf '%s\n' "$out" | sed -n 1p); root=$(printf '%s\n' "$out" | sed -n 2p)
  clone=$(printf '%s\n' "$out" | sed -n 3p); head=$(printf '%s\n' "$out" | sed -n 4p); src=$(printf '%s\n' "$out" | sed -n 5p)
  wt="$root/worktrees/$id"; tdir="$root/tasks/$id"
  if [ -n "$skill" ] && [ "$src" = builtin ]; then
    local builtin_workflow
    case "$kind" in
      review) builtin_workflow=review ;;
      ship) builtin_workflow="draft PR workflow" ;;
      research) builtin_workflow="research report workflow" ;;
    esac
    warn "$skill_label skill $skill not found on $host; using the built-in $builtin_workflow"
    skill=''
  fi

  local meta; meta=$(meta_file "$id")
  mkdir -p "$TASKS_DIR/$id"
  : > "$TASKS_DIR/$id/status"
  {
    printf 'id=%s\nkind=%s\nproject=%s\nhost=%s\nagent=%s\nmodel=%s\nmode=%s\n' "$id" "$kind" "$project" "$host" "$agent" "$model" "$wmode"
    printf 'agent_from=%s\nmodel_from=%s\n' "$agent_from" "$model_from"
    printf 'branch=%s\nbase=%s\nworktree=%s\ntask_dir=%s\nsession=%s\nsession_uuid=%s\n' "$branch" "$base" "$wt" "$tdir" "$session" "$uuid"
    printf 'clone=%s\n' "$clone"
    printf 'summary=%s\n' "$summary"
    # Never pr= for a review: that key is the task's own PR (lib/prs.sh).
    [ "$kind" = review ] && printf 'review_pr=%s\nreview_state=%s\nreview_head=%s\nreview_skill=%s\nreview_skill_from=%s\n' "$pr_url" "$st" "$head" "$skill" "$src"
    [ "$review_report" = 1 ] && printf 'review_report=1\n'
    [ -n "$slack_thread" ] && printf 'slack_channel=%s\nslack_ts=%s\n' "${slack_thread%%:*}" "${slack_thread#*:}"
    [ "$kind" = review ] && [ "$P_REVIEW_AUTO_APPROVE" = true ] && printf 'review_auto_approve=true\n'
    [ "$kind" = ship ] && printf 'pr_skill=%s\npr_skill_from=%s\n' "$skill" "$src"
    [ "$kind" = research ] && printf 'report_skill=%s\nreport_skill_from=%s\n' "$skill" "$src"
    printf 'created=%s\nstate=starting\nspawn_pid=%s\nstatus_off=0\nrings=0\n' "$(now)" "$$"
  } > "$meta.tmp.$$" && mv "$meta.tmp.$$" "$meta" || die "could not write the task record"

  export TPL_ID=$id TPL_KIND=$kind TPL_PROJECT=$project TPL_BRANCH=$branch TPL_BASE=$base
  export TPL_WORKTREE=$wt TPL_TASK_DIR=$tdir TPL_STATUS="$tdir/status" TPL_INBOX="$tdir/inbox" TPL_MAX_PRS=$MAX_PRS
  export TPL_TASK=$task TPL_PR_URL='' TPL_PR_NUMBER='' TPL_PR_HEAD='' TPL_PR_REPO='' TPL_PR_STATE='' TPL_REVIEW_HOW='' TPL_PR_HOW='' TPL_REPORT_HOW=''
  if [ "$kind" = review ]; then
    export TPL_PR_URL=$pr_url TPL_PR_NUMBER=$pr_num TPL_PR_HEAD=$head TPL_PR_REPO=$pr_repo TPL_PR_STATE=$st
    if [ "$src" = builtin ]; then TPL_REVIEW_HOW=$(render_tpl "$MINION_ROOT/templates/review-how-builtin.md")
    else TPL_REVIEW_HOW=$(render_tpl "$MINION_ROOT/templates/review-how-skill.md"); fi
    if [ "$review_report" = 1 ]; then
      TPL_REVIEW_OPTIONAL='kept in the private report'
      TPL_REVIEW_ACTION='report_only'
      TPL_REVIEW_POLICY=$(render_tpl "$MINION_ROOT/templates/review-result-report.md")
    else
      TPL_REVIEW_OPTIONAL='escalated'
      TPL_REVIEW_ACTION='decide'
      TPL_REVIEW_POLICY=$(render_tpl "$MINION_ROOT/templates/review-result-decision.md")
    fi
    export TPL_REVIEW_HOW TPL_REVIEW_OPTIONAL TPL_REVIEW_ACTION TPL_REVIEW_POLICY
  elif [ "$kind" = ship ]; then
    if [ "$src" = builtin ]; then
      TPL_PR_HOW='Use `gh pr create --draft`. Write a concise title and describe what changed, why, and how you verified it.'
    else
      TPL_PR_HOW="Read \`$tdir/pr-skill/SKILL.md\` and the resources it references in that folder. Use that copy of the skill to write and open each PR. Follow this brief for draft status, reporting, approval, and babysitting."
    fi
    export TPL_PR_HOW
  else
    if [ "$src" = builtin ]; then
      TPL_REPORT_HOW='After the Summary, present the main findings with the evidence needed to support them. Include open questions or recommendations where they help the reader act.'
    else
      TPL_REPORT_HOW="Read \`$tdir/report-skill/SKILL.md\` and the resources it references in that folder. Use that copy only to write the research report. The requirements below take precedence over the skill."
    fi
    export TPL_REPORT_HOW
  fi
  TPL_DOD=$(render_tpl "$MINION_ROOT/templates/dod-$kind.md"); export TPL_DOD
  TPL_INBOX_RULES=$(render_tpl "$MINION_ROOT/templates/inbox-$wmode.md"); export TPL_INBOX_RULES
  render_tpl "$MINION_ROOT/templates/brief.md" > "$TASKS_DIR/$id/brief.md"
  host_write "$host" "$tdir/brief.md" < "$TASKS_DIR/$id/brief.md" || die "could not write the brief on $host"

  start_worker_session "$id" fresh || { meta_set "$id" state failed; die "could not start the worker session ($id is marked failed; clean up with: minion done $id --discard)"; }
  meta_set "$id" state working
  log "spawned $id ($kind, $project, $host, $agent${model:+ $model}${pr_url:+, $pr_url})"
  echo "spawned $id: $kind on $project ($host, $agent${model:+ $model}), branch $branch${pr_url:+, reviewing $pr_url}"
  echo "attach: $(host_attach_cmd "$host" "$session")"
}

# A headless worker's live take-over state, read on its host (the record's
# `mode` is the kind of worker and stays `headless` during a take-over). One
# line per task, "<id> <take> <queued>" (plus compact usage JSON when requested). Take is `live` (an interactive
# take-over session is running: the pid the runner put in hl.takepid is alive,
# or, from runners older than hl.takepid, hl.turn says interactive), `pending`
# (minion take is waiting for the turn to end), `editing` (on hold for minion
# edit), `-` (none) or `?` (host unreachable); queued counts the messages
# waiting in its inbox (`?` when unknown). One round trip per host; a Coder
# host's answer is reused for LIVE_CACHE_SECS so the list views stay cheap.
# --fresh skips that cache; --cached takes a Coder host's last answer however
# old and never connects (`?` without one), for a first look that must not
# wait on coder ssh (minion tui's first paint).
LIVE_CACHE_SECS=15
task_live() {  # [--usage] [--fresh|--cached] <id>...
  local fresh=0 cached=0 usage=0 id h host dir hosts='' recs='' cache out at t0 how agent mode
  [ "${1:-}" != --usage ] || { usage=1; shift; }
  case "${1:-}" in --fresh) fresh=1; shift ;; --cached) cached=1; shift ;; esac
  for id in "$@"; do
    host=$(meta_get "$id" host)
    agent=- mode=-
    if [ "$usage" = 1 ]; then
      agent=$(meta_get "$id" agent); mode=$(meta_get "$id" mode)
    fi
    recs="$recs$id $host ${agent:--} ${mode:--} $(meta_get "$id" task_dir)
"
    case " $hosts " in *" $host "*) ;; *) hosts="$hosts $host" ;; esac
  done
  for host in $hosts; do
    local args=() want=''
    while read -r id h agent mode dir; do
      [ "$h" = "$host" ] || continue
      args+=("$id" "$dir" "$agent" "$mode"); want="$want $id"
    done <<EOF
$recs
EOF
    out=''; cache="$STATE_DIR/live.$host" at=0 t0=${EPOCHREALTIME:-$SECONDS} how=local
    [ "$usage" = 1 ] || cache="$cache.basic"
    [ -s "$cache" ] && at=$(sed -n '1s/^at \([0-9]*\)$/\1/p' "$cache")
    if [ "$host" != local ] && [ "$fresh" = 0 ] && { [ "$cached" = 1 ] || [ $(( $(now) - ${at:-0} )) -lt "$LIVE_CACHE_SECS" ]; }; then
      [ -s "$cache" ] && out=$(sed 1d "$cache") how="cache, $(( $(now) - ${at:-0} ))s old"
      for id in $want; do printf '%s\n' "$out" | grep -q "^$id " || { out=''; break; }; done
      [ -n "$out" ] || how="no usable cache"
    fi
    if [ -z "$out" ] && { [ "$cached" = 0 ] || [ "$host" = local ]; } && host_known "$host"; then
      [ "$host" = local ] || how="coder ssh"
      out=$({
        [ "$usage" = 0 ] || cat "$MINION_ROOT/lib/usage.sh"
        cat <<'EOF'
while [ $# -ge 4 ]; do
  id=$1 t=$2 agent=$3 mode=$4; shift 4
  take=- pid=$(cat "$t/hl.takepid" 2>/dev/null)
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then take=live
  elif [ -z "$pid" ] && [ "$(cat "$t/hl.turn" 2>/dev/null)" = interactive ]; then take=live
  elif [ -f "$t/takeover" ]; then take=pending
  elif [ -f "$t/editing" ]; then take=editing
  fi
  printf '%s %s %s' "$id" "$take" "$(ls "$t/inbox" 2>/dev/null | grep -c '\.msg$')"
  if [ "$mode" != - ]; then printf ' %s' "$(task_usage "$t" "$agent" "$mode")"; fi
  printf '\n'
done
EOF
      } | host_run "$host" "${args[@]}" 2>/dev/null) || out=''
      if [ "$host" != local ] && [ -n "$out" ]; then mkdir -p "$STATE_DIR"; printf 'at %s\n%s\n' "$(now)" "$out" > "$cache"; fi
    fi
    timing_log "$t0" "task_live $host: $(( ${#args[@]} / 4 )) task(s) via $how"
    for id in $want; do
      printf '%s\n' "$out" | grep -m 1 "^$id " || echo "$id ? ?"
    done
  done
}

# What a worker is doing right now, from its record and task_live's take:
# headless, interactive, taken-over, take-pending, on-hold, or unknown (a
# headless worker whose host can't be reached).
live_mode() {  # <id> <take>
  [ "$(meta_get "$1" mode)" = headless ] || { echo interactive; return; }
  case "$2" in live) echo taken-over ;; pending) echo take-pending ;; editing) echo on-hold ;; '?') echo unknown ;; *) echo headless ;; esac
}

# One JSON object per task: its meta fields plus the last status line, its PRs,
# and from task_live: `take` (live|pending|editing, "" for none or unknown) and
# `queued` and `usage` (null when unavailable). Closed tasks use their saved aggregate.
# One jq per task, which also builds its PRs ({n,url,state,branch,base}) from
# the prs file and the record it already holds. --cached: task_live --cached (no coder ssh).
status_json() {
  local id first=1 ids='' live_ids='' live='' take q lid ltake lq usage lu prs t0 snapshot
  t0=${EPOCHREALTIME:-$SECONDS}
  for id in $(task_ids); do
    [ "$(meta_get "$id" archived)" = 1 ] && [ -z "${MINION_ALL:-}" ] && continue
    ids="$ids $id"
    if [ "$(meta_get "$id" archived)" != 1 ] || [ ! -s "$TASKS_DIR/$id/usage.json" ]; then
      live_ids="$live_ids $id"
    fi
  done
  # shellcheck disable=SC2086
  [ -n "$live_ids" ] && live=$(task_live --usage ${1:+"$1"} $live_ids)
  printf '['
  for id in $ids; do
    [ $first = 1 ] || printf ','; first=0
    take='' q='' usage=null
    while read -r lid ltake lq lu; do
      [ "$lid" = "$id" ] && { take=$ltake q=$lq usage=${lu:-null}; break; }
    done <<EOF
$live
EOF
    case "$take" in live|pending|editing) ;; *) take='' ;; esac
    case "$q" in ''|*[!0-9]*) q=null ;; esac
    snapshot="$TASKS_DIR/$id/usage.json"
    if [ "$usage" = null ] && [ -s "$snapshot" ]; then usage=$(cat "$snapshot"); fi
    prs=$(prs_file "$id")
    [ -s "$prs" ] || task_prs "$id" >/dev/null  # an older record's pr= becomes the prs file
    [ -f "$prs" ] || prs=/dev/null
    jq -Rn --arg last "$(tail -n 1 "$TASKS_DIR/$id/status" 2>/dev/null)" --rawfile prs "$prs" \
      --arg take "$take" --argjson queued "$q" --arg usage "$usage" \
      '[inputs | capture("^(?<k>[^=]+)=(?<v>.*)$")] | reduce .[] as $p ({}; .[$p.k] = $p.v)
       | . as $m
       | .last_status = $last
       | .prs = [$prs | splits("\n") | capture("^\\s*(?<n>\\S+)\\s*(?<url>.*?)\\s*$")
                 | {n: ((.n | tonumber?) // .n), url, state: ($m["pr\(.n)_state"] // ""),
                    branch: ($m["pr\(.n)_branch"] // ""), base: ($m["pr\(.n)_base"] // "")}]
       | .take = $take | .queued = $queued | .usage = (try ($usage | fromjson) catch null)' \
      < "$(meta_file "$id")"
  done
  printf ']\n'
  # shellcheck disable=SC2086
  timing_log "$t0" "status --json${1:+ $1}: $(set -- $ids; echo $#) task(s)"
}

# The sentence that says where a taken-over worker's messages are.
queued_note() {  # <id> <queued> [you]
  local n=$2 what who="the user exits" run=runs
  [ "${3:-}" = you ] && { who="you exit"; run=run; }
  case "$n" in 1) what="1 message waits" ;; ''|'?') what="messages wait" ;; *) what="$n messages wait" ;; esac
  echo "$what in its inbox until $who its session (/exit or Ctrl-D in the agent) or $run: minion release $1"
}

cmd_status() {
  local id ids state pr age live take q mode
  if [ "${1:-}" = --json ]; then
    shift
    local cached=''
    while [ $# -gt 0 ]; do
      case "$1" in
        --cached) cached=--cached ;;
        --all) local MINION_ALL=1 ;;
        *) die "usage: minion status --json [--cached] [--all]" ;;
      esac
      shift
    done
    status_json ${cached:+"$cached"}; return
  fi
  # The supervisor's agent and model as config sets them (the UIs show them).
  [ "${1:-}" = supervisor ] && { printf 'agent=%s\nmodel=%s\n' "$SUPERVISOR_AGENT" "$SUPERVISOR_MODEL"; return; }
  ids=$(task_ids)
  if [ -n "${1:-}" ]; then
    task_exists "$1" || die "no task $1"
    # The record, with `mode` saying what the worker is doing now (taken-over
    # while someone has it in an interactive session), plus its waiting messages.
    read -r _ take q <<EOF
$(task_live --fresh "$1")
EOF
    mode=$(live_mode "$1" "$take")
    sed "s/^mode=.*/mode=$mode/" "$(meta_file "$1")"
    echo "queued=$q"
    case "$mode" in
      taken-over) echo "--- taken over: the user has $1 in an interactive session; $(queued_note "$1" "$q")" ;;
      take-pending) echo "--- take-over pending: minion take is waiting for $1's current turn to end" ;;
      on-hold) echo "--- on hold: the user is editing $1's worktree (minion edit); messages wait until the edit ends" ;;
    esac
    if [ "$(pr_count "$1")" -gt 0 ]; then
      echo "--- PRs"
      task_prs "$1" | while read -r n url; do
        printf '%s  %-7s %s  (%s -> %s)\n' "$n" "$(meta_get "$1" "pr${n}_state")" "$url" "$(meta_get "$1" "pr${n}_branch")" "$(meta_get "$1" "pr${n}_base")"
      done
    fi
    echo "--- recent status"; tail -n 10 "$TASKS_DIR/$1/status"; return
  fi
  local slack=''
  if [ "$SLACK_ENABLED" = 1 ]; then   # a line only when the bridge is not healthy
    slack=$(slack_bridge_health); case "$slack" in ok*) slack='' ;; *) slack=${slack#*$(printf '\t')} ;; esac
  fi
  [ -n "$ids" ] || { echo "no tasks"; [ -z "$slack" ] || echo "$slack"; return; }
  local shown=''
  for id in $ids; do
    [ "$(meta_get "$id" archived)" = 1 ] && [ -z "${MINION_ALL:-}" ] && continue
    shown="$shown $id"
  done
  # shellcheck disable=SC2086
  [ -n "$shown" ] && live=$(task_live $shown)
  printf '%-22s %-8s %-14s %-12s %-15s %-6s %-12s %-4s %s\n' TASK KIND PROJECT HOST STATE AGE MODE MSGS PR
  for id in $shown; do
    state=$(meta_get "$id" state); pr=$(prs_summary "$id")
    [ -n "$pr" ] || pr=$(meta_get "$id" review_pr)   # a review shows the PR it reviews
    age=$(( ($(now) - $(meta_get "$id" created)) / 60 ))m
    take=$(printf '%s\n' "$live" | sed -n "s/^$id \([^ ]*\) .*/\1/p"); q=$(printf '%s\n' "$live" | sed -n "s/^$id [^ ]* //p")
    printf '%-22s %-8s %-14s %-12s %-15s %-6s %-12s %-4s %s\n' "$id" "$(meta_get "$id" kind)" "$(meta_get "$id" project)" "$(meta_get "$id" host)" "$state" "$age" "$(live_mode "$id" "$take")" "${q:-?}" "$pr"
  done
  [ -z "$slack" ] || echo "$slack"
}

cmd_peek() {  # <id> [lines]
  local id=${1:-}; [ -n "$id" ] || die "usage: minion peek <id|supervisor> [lines]"
  if [ "$id" = supervisor ]; then host_tmux_capture local "$SUP_SESSION" "${2:-40}"; return; fi
  task_exists "$id" || die "no task $id"
  host_tmux_capture "$(meta_get "$id" host)" "minion-$id" "${2:-40}" || die "$id: session not running"
}

# Workers and the watcher open read-only (tmux attach -r), so stray keys never
# reach a worker; --write (or `minion take`) to type into one. The supervisor is
# always writable: attaching is how you talk to it.
cmd_attach() {  # <id> [--write] [--print]
  local id=${1:-} cmd a print=0 ro=ro
  [ -n "$id" ] || die "usage: minion attach <id|supervisor|watch> [--write] [--print]"
  shift
  for a in "$@"; do case "$a" in --print) print=1 ;; --write) ro='' ;; *) die "attach: unknown option $a" ;; esac; done
  case "$id" in
    supervisor) cmd=$(host_attach_cmd local "$SUP_SESSION") ;;
    watch) cmd=$(host_attach_cmd local "$WATCH_SESSION" "$ro") ;;
    *) task_exists "$id" || die "no task $id"; cmd=$(host_attach_cmd "$(meta_get "$id" host)" "minion-$id" "$ro") ;;
  esac
  if [ "$print" = 1 ] || [ ! -t 0 ]; then
    echo "$cmd"
    if [ "$id" != supervisor ] && [ "$id" != watch ]; then
      if [ "$(meta_get "$id" mode)" = headless ]; then
        echo "read-only live view; to take over the conversation: minion take $id"
      else
        echo "resume after exit (in $(meta_get "$id" worktree)): $(agent_resume_cmd "$(meta_get "$id" agent)" "$(meta_get "$id" session_uuid)" "$(meta_get "$id" model)")"
      fi
    fi
    return 0
  fi
  # shellcheck disable=SC2086
  exec $cmd
}

# Hand a taken-over worker back to headless mode without going into its session:
# stop the interactive agent the runner started (the conversation is saved as it
# goes; a reply still being written is cut off). Also cancels a take-over that is
# still waiting for the current turn to end, and clears an edit hold left behind
# by a `minion edit` that could not clean up.
cmd_release() {  # <id>
  local id=${1:-} out
  task_exists "$id" || die "usage: minion release <id>"
  [ "$(meta_get "$id" mode)" = headless ] || die "$id runs interactively, so there is nothing to hand back (minion attach $id --write to talk to it)"
  out=$(host_run "$(meta_get "$id" host)" "$(meta_get "$id" task_dir)" <<'EOF'
t=$1
turn() { cat "$t/hl.turn" 2>/dev/null; }
if [ -f "$t/editing" ]; then rm -f "$t/editing" "$t/edit.base" "$t/edit.index"; echo unheld; exit 0; fi
if [ "$(turn)" != interactive ]; then
  if [ -f "$t/takeover" ]; then rm -f "$t/takeover"; echo cancelled; else echo none; fi
  exit 0
fi
pid=$(cat "$t/hl.takepid" 2>/dev/null)
{ [ -n "$pid" ] && kill -TERM "$pid" 2>/dev/null; } || { echo nopid; exit 0; }
i=0; while [ "$(turn)" = interactive ] && [ $i -lt 40 ]; do sleep 0.25; i=$((i + 1)); done
if [ "$(turn)" = interactive ]; then kill -KILL "$pid" 2>/dev/null; sleep 1; fi
if [ "$(turn)" = interactive ]; then echo stuck; else echo released; fi
EOF
) || die "cannot reach $id's host"
  case "$out" in
    released) log "released $id"; echo "$id is back in headless mode; messages that waited run next." ;;
    unheld) log "released the edit hold on $id"; echo "released the edit hold on $id; waiting messages run next." ;;
    cancelled) log "cancelled take-over of $id"; echo "cancelled the pending take-over of $id; it stays headless." ;;
    none) echo "$id is not taken over; nothing to release." ;;
    nopid) die "$id is taken over, but minion cannot find its agent (it was taken over before minion release existed). Go in and exit it: minion attach $id --write, then /exit" ;;
    stuck) die "$id's agent did not exit; check its session: minion attach $id --write" ;;
    *) die "could not release $id: $out" ;;
  esac
}

# Follow a worker's output. Headless workers: their transcript, formatted like
# their pane (or as JSON events with --json, for the web page). Interactive
# workers and the supervisor have no transcript, so this follows their screen.
cmd_tail() {  # <id> [-n <events>|--all] [--no-follow] [--json]
  local id=${1:-} n=40 follow=1 fmt=text host
  [ -n "$id" ] || die "usage: minion tail <id> [-n <events>|--all] [--no-follow] [--json]"
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      -n) n=${2:-}; shift 2 || die "-n needs a number"; case "$n" in ''|*[!0-9]*) die "-n needs a number" ;; esac ;;
      --all) n=all; shift ;;
      --no-follow) follow=0; shift ;;
      --json) fmt=json; shift ;;
      *) die "tail: unknown option $1" ;;
    esac
  done
  if [ "$id" != supervisor ]; then task_exists "$id" || die "no task $id"; fi
  if [ "$id" = supervisor ] || [ "$(meta_get "$id" mode)" != headless ]; then
    [ "$fmt" = json ] && die "$id has no transcript (only headless workers do); use minion peek"
    if [ "$follow" = 0 ] || [ ! -t 1 ]; then cmd_peek "$id" 60; return; fi
    while :; do clear; cmd_peek "$id" "$(( $(tput lines 2>/dev/null || echo 40) - 2 ))"; sleep 2; done
  fi
  host=$(meta_get "$id" host)
  { cat "$MINION_ROOT/lib/render.sh"; cat <<'EOF'
tdir=$1 agent=$2 n=$3 follow=$4 fmt=$5
f="$tdir/transcript.jsonl"
[ -d "$tdir" ] || { echo "task folder $tdir is gone" >&2; exit 4; }
out() { if [ "$fmt" = json ]; then cat; else minion_text; fi; }
size=0
if [ -f "$f" ]; then
  size=$(wc -c < "$f" | tr -d ' ')
  if [ "$n" = all ]; then head -c "$size" "$f" | minion_events "$agent" | out
  else head -c "$size" "$f" | minion_events "$agent" | tail -n "$n" | out
  fi
fi
[ "$follow" = 1 ] || exit 0
touch "$f"
tail -c +"$((size + 1))" -F "$f" 2>/dev/null | minion_events "$agent" | out
EOF
  } | host_run "$host" "$(meta_get "$id" task_dir)" "$(meta_get "$id" agent)" "$n" "$follow" "$fmt"
}

# Take over a headless worker: switch its pane to an interactive session on the
# same conversation (after the current turn, or now with --now), then attach.
cmd_take() {  # <id> [--now] [--print]
  local id=${1:-} now=0 print=0 a host tdir t state live q
  task_exists "$id" || die "usage: minion take <id> [--now] [--print]"
  shift
  for a in "$@"; do case "$a" in --now) now=1 ;; --print) print=1 ;; *) die "take: unknown option $a" ;; esac; done
  host=$(meta_get "$id" host); tdir=$(meta_get "$id" task_dir)
  if [ "$(meta_get "$id" mode)" != headless ]; then
    [ "$print" = 1 ] && { cmd_attach "$id" --write --print; return; }
    cmd_attach "$id" --write; return
  fi
  host_tmux_alive "$host" "minion-$id" || die "$id is not running (minion resume $id)"
  read -r _ live _ <<EOF
$(task_live --fresh "$id")
EOF
  # Already taken over (someone detached without exiting): just go back in.
  # Asking again would leave a `takeover` file behind, and exiting would then
  # start a second take-over instead of handing the worker back.
  if [ "$live" = live ]; then
    echo "$id is already taken over; reattaching."
  else
    state=$(host_run "$host" "$tdir" "$now" <<'EOF'
touch "$1/takeover"
if [ "$2" = 1 ] && [ -s "$1/hl.pid" ]; then kill "$(cat "$1/hl.pid")" 2>/dev/null; fi
cat "$1/hl.turn" 2>/dev/null
EOF
)
    [ "$state" = running ] && [ "$now" = 0 ] && echo "waiting for $id's current turn to finish (Ctrl-C and rerun with --now to stop the turn)..."
    t=0
    while :; do
      state=$(host_run "$host" "$tdir" <<'EOF'
[ -f "$1/takeover" ] && echo pending || cat "$1/hl.turn" 2>/dev/null
EOF
)
      [ "$state" = interactive ] && break
      sleep 1; t=$((t + 1))
      [ $((t % 60)) = 0 ] && echo "still waiting ($t s)..."
    done
    log "take-over $id"
  fi
  echo "$id is yours until you end the take-over: exit the agent (/exit or Ctrl-D) or run minion release $id, and minion gets it back."
  echo "Detaching (Ctrl-b d) does not end it: $id stays taken over and messages to it wait until you end it."
  if [ "$print" = 1 ] || [ ! -t 0 ]; then host_attach_cmd "$host" "minion-$id"; return 0; fi
  # shellcheck disable=SC2046
  $(host_attach_cmd "$host" "minion-$id")
  # Back here after a detach (or when the session ended): say what state it is in.
  read -r _ live q <<EOF
$(task_live --fresh "$id")
EOF
  if [ "$live" = live ]; then
    echo "You detached; $id is still taken over and $(queued_note "$id" "$q" you). Go back in: minion take $id"
  fi
}

# ---- minion edit: steer a headless worker by editing its worktree ----

EDIT_DIFF_MAX=40960   # bytes of diff sent with an edit; above it only the stat goes

# The worktree's current files (tracked and untracked, .gitignore respected) as a
# tree id, through a temporary index (seeded from the real one, so only changed
# files are hashed) so the real index is untouched. Prints "<tree> <head> <short
# head>"; with save=1 it also keeps that line in edit.base, the edit's base.
edit_snap() {  # <id> [save]
  host_run "$(meta_get "$1" host)" "$(meta_get "$1" task_dir)" "$(meta_get "$1" worktree)" "${2:-0}" <<'EOF'
t=$1 save=$3
cd "$2" 2>/dev/null || exit 4
if [ ! -f "$t/edit.index" ]; then
  real=$(git rev-parse --git-path index) || exit 5
  if [ -f "$real" ]; then cp "$real" "$t/edit.index" || exit 5; fi
fi
export GIT_INDEX_FILE="$t/edit.index"
git add -A . >/dev/null || exit 5
line="$(git write-tree) $(git rev-parse HEAD) $(git rev-parse --short HEAD)" || exit 5
[ "$save" = 1 ] && printf '%s\n' "$line" > "$t/edit.base"
printf '%s\n' "$line"
EOF
}

# Hold a headless worker, open a shell in its worktree, and when the shell exits
# send the worker what changed (and an optional note) as its next message.
cmd_edit() {  # <id> [--now]
  local id=${1:-} now=0 a host tdir wt tr out state owner t idle base after note stat diff size msg
  task_exists "$id" || die "usage: minion edit <id> [--now]"
  shift
  for a in "$@"; do case "$a" in --now) now=1 ;; *) die "edit: unknown option $a" ;; esac; done
  [ "$(meta_get "$id" mode)" = headless ] || die "$id runs interactively; talk to it with: minion attach $id --write"
  [ "$(meta_get "$id" kind)" = review ] && die "review tasks keep the PR head read-only; nothing to edit"
  host=$(meta_get "$id" host); tdir=$(meta_get "$id" task_dir); wt=$(meta_get "$id" worktree)
  tr=$(host_transport "$host")
  # Said before the first round-trip to a Coder host: the hold, the wait for the
  # turn and the snapshot all go over coder ssh. The TUI's e leaves it to us.
  case "$tr" in coder:*) echo "Connecting to ☁️ $host (Coder workspace ${tr#coder:})…" ;; esac
  host_tmux_alive "$host" "minion-$id" || die "$id is not running (minion resume $id)"

  # Claim the hold. The marker names this edit (machine and pid), so one whose
  # minion edit is gone can be picked up again by the next minion edit here.
  owner="$(hostname) $$"
  out=$(host_run "$host" "$tdir" "$wt" "$now" "$owner" <<'EOF'
t=$1 wt=$2 now=$3 owner=$4
if [ "$(cat "$t/hl.turn" 2>/dev/null)" = interactive ] || [ -f "$t/takeover" ]; then echo taken; exit 0; fi
if [ -f "$t/editing" ]; then echo "held $(cat "$t/editing")"; exit 0; fi
[ -d "$wt" ] || { echo nowt; exit 0; }
( set -C; printf '%s\n' "$owner" > "$t/editing" ) 2>/dev/null || { echo held; exit 0; }
rm -f "$t/edit.base" "$t/edit.index"
if [ "$now" = 1 ] && [ -s "$t/hl.pid" ]; then kill "$(cat "$t/hl.pid")" 2>/dev/null; fi
echo "ok $(cat "$t/hl.turn" 2>/dev/null)"
EOF
) || die "cannot reach $id's host"
  case "$out" in
    taken) die "$id is taken over; exit it or run minion release $id first" ;;
    nowt) die "$id's worktree $wt is gone" ;;
    "held $(hostname) "[0-9]*)
      # Left by a minion edit on this machine that is no longer running.
      kill -0 "${out##* }" 2>/dev/null && die "$id is already being edited; if that session is gone, run minion release $id"
      host_run "$host" "$tdir" "$owner" <<'EOF' || die "cannot reach $id's host"
printf '%s\n' "$2" > "$1/editing"
EOF
      echo "picking up your earlier edit of $id, whose changes were not sent"
      state=editing ;;
    held*) die "$id is already being edited; if that session is gone, run minion release $id" ;;
    ok*) state=${out#ok } ;;
    *) die "could not hold $id: $out" ;;
  esac
  # From here on, every way out releases the hold (edit_end), except a failed
  # read of the changes, which keeps it so they can still be sent.
  EDIT_ID=$id EDIT_KEEP=0
  trap edit_end EXIT
  trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
  log "edit hold on $id"

  [ "$state" = running ] && [ "$now" = 0 ] && echo "waiting for $id's current turn to finish (Ctrl-C and rerun with --now to stop the turn)..."
  t=0 idle=0
  while :; do
    state=$(host_run "$host" "$tdir" <<'EOF'
cat "$1/hl.turn" 2>/dev/null
EOF
) || die "cannot reach $id's host"
    case "$state" in
      editing) break ;;
      running) idle=0 ;;
      interactive) die "$id is taken over; exit it or run minion release $id first" ;;
      *) idle=$((idle + 1))
         # A runner started before minion edit existed never says "editing".
         [ "$idle" -ge 5 ] && die "$id's runner predates minion edit; restart it with: minion resume $id (stop its session first: $(host_kill_cmd "$host" "minion-$id"))" ;;
    esac
    sleep 1; t=$((t + 1))
    [ $((t % 60)) = 0 ] && echo "still waiting ($t s)..."
  done

  base=$(host_run "$host" "$tdir" <<'EOF'
cat "$1/edit.base" 2>/dev/null
exit 0
EOF
) || die "cannot reach $id's host"
  if [ -z "$base" ]; then
    base=$(edit_snap "$id" 1) || die "could not read $id's worktree $wt"
  fi

  echo "Editing $id's worktree ($wt) on $(edit_place "$host" "$tr")."
  echo "$id is on hold. Exit the shell (exit or Ctrl-D) to send your changes."
  # Ctrl-C belongs to the shell now; a handler (not an ignore) is reset in the child.
  trap : INT
  # The shell's stderr goes to the terminal too: shells are only interactive when
  # it is one, and the TUI reads minion's stderr through a pipe.
  if [ -t 0 ]; then bash -c "$(host_shell_cmd "$host" "$wt" "$id")" 2>/dev/tty || true
  else bash -c "$(host_shell_cmd "$host" "$wt" "$id")" || true; fi
  trap 'exit 130' INT

  # Reading the changes (and, for Coder, every step from here) goes over coder ssh.
  case "$tr" in
    local) echo "Checking $id's worktree for changes…" ;;
    *) echo "Checking $id's worktree for changes… (over coder ssh on $(edit_place "$host" "$tr"))" ;;
  esac
  after=$(edit_snap "$id") || {
    EDIT_KEEP=1
    die "could not read $id's changes; they are still in its worktree. Run minion edit $id again to send them ($id stays on hold until then, or until minion release $id)."
  }
  set -- $base; local btree=$1 bhead=$2 bshort=$3
  set -- $after; local atree=$1 ahead=$2 ashort=$3
  local changed=0
  { [ "$btree" != "$atree" ] || [ "$bhead" != "$ahead" ]; } && changed=1
  # Same tree and same HEAD: nothing to steer with, so no note, no message; just end the hold.
  if [ "$changed" = 0 ]; then
    echo "No changes; nothing sent to $id."
    return 0
  fi
  echo "Sending edit changes to $id…"
  out=$(host_run "$host" "$wt" "$btree" "$atree" "$EDIT_DIFF_MAX" <<'EOF'
cd "$1" || exit 4
size=$(git diff --no-color --no-ext-diff "$2" "$3" | wc -c | tr -d ' ')
echo "$size"
git diff --no-color --stat "$2" "$3"
echo "@@minion-diff@@"
[ "$size" -le "$4" ] && git diff --no-color --no-ext-diff "$2" "$3"
exit 0
EOF
) || { EDIT_KEEP=1; die "could not read $id's changes; they are still in its worktree. Run minion edit $id again to send them ($id stays on hold until then, or until minion release $id)."; }
  size=$(printf '%s\n' "$out" | sed -n 1p)
  stat=$(printf '%s\n' "$out" | sed '1d; /^@@minion-diff@@$/,$d')
  diff=$(printf '%s\n' "$out" | sed '1,/^@@minion-diff@@$/d')

  printf '%s\n' "${stat:-HEAD moved}" | tail -n 1
  note=''
  if [ -t 0 ]; then
    printf 'Note for %s (optional, Enter to skip): ' "$id"
    IFS= read -r note || note=''
  fi
  msg="The user edited your worktree directly (minion edit) to show you how they want this work to go.
Their edits are in the files now, uncommitted. Treat them as steering: keep or adapt them and continue
in that direction. Don't silently revert them; if you change or drop any of them, say why in your report."
  [ -n "$note" ] && msg="$msg

Note from the user: $note"
  msg="$msg
"
  [ -n "$stat" ] && msg="$msg
$stat"
  [ "$bhead" != "$ahead" ] && msg="$msg
HEAD moved from $bshort to $ashort during the edit: the user committed too."
  if [ "$size" -gt "$EDIT_DIFF_MAX" ]; then
    msg="$msg

The full diff is over 40 KB; see it in your worktree with: git diff $btree $atree"
  elif [ -n "$diff" ]; then
    msg="$msg

Diff (base tree $btree, after tree $atree):
$diff"
  fi
  # Show exactly what the worker gets, then deliver it.
  printf '\n── Message to %s ──────────────────────────────\n%s\n── End of message ──────────────────────────────\n\n' "$id" "$msg"
  # Into the inbox before the hold ends, so it runs in one turn with any messages that waited.
  # A subshell, so a failed delivery (cmd_send dies) can still say what that means here.
  ( cmd_send "$id" "$msg" ) >/dev/null \
    || die "not delivered to $id; your edits are still in its worktree, uncommitted. Tell it about them with: minion send $id"
  echo "Sent to $id; it gets this as its next turn."
}

# Where a worker runs, for the edit banner: 💻 local or ☁️ <host>.
edit_place() {  # <host> <transport>
  case "$2" in local) echo "💻 local" ;; *) echo "☁️ $1" ;; esac
}

# The EXIT trap of cmd_edit: end the hold (unless the changes could not be read).
edit_end() {
  local rc=$?
  trap - EXIT INT TERM HUP
  if [ "$EDIT_KEEP" != 1 ]; then
    host_run "$(meta_get "$EDIT_ID" host)" "$(meta_get "$EDIT_ID" task_dir)" <<'EOF' \
      || warn "could not end the hold on $EDIT_ID; run: minion release $EDIT_ID"
rm -f "$1/editing" "$1/edit.base" "$1/edit.index"
EOF
    log "edit hold on $EDIT_ID ended"
  fi
  exit "$rc"
}

cmd_send() {  # <id|supervisor> <text...>
  local id=${1:-}; shift || true
  local text="$*"
  [ -n "$id" ] && [ -n "$text" ] || die "usage: minion send <id|supervisor> <text>"
  if [ "$text" = - ]; then text=$(cat); fi
  if [ "$id" = supervisor ]; then
    # Tag the source: the Slack bridge, web page and TUI set MINION_FROM; a bare CLI send is "cli".
    # If the user is typing there, the doorbell waits for a later watcher round.
    sup_post "${MINION_FROM:-cli}: $text"; sup_doorbell || true; echo "sent to supervisor"; return
  fi
  task_exists "$id" || die "no task $id"
  # A review's answer counts once, whoever gives it: it goes through minion decide.
  if [ "$(meta_get "$id" kind)" = review ] && is_post_answer "$text"; then
    cmd_decide "$id" "$text" --from "${MINION_FROM:-cli}"; return
  fi
  send_worker "$id" "$text"
}

send_worker() {  # <id> <text>: deliver to a worker as is
  local id=$1 text=$2 reopen=1
  # A worker that reported done but still runs takes a new turn on this message:
  # mark it working again, in its status file too, until it reports. Written
  # before the doorbell so its next report always lands after this line.
  # Questions leave the review result intact. Only a re-review starts new work.
  if [ "$(meta_get "$id" kind)" = review ]; then
    case "$text" in re-review*) ;; *) reopen=0 ;; esac
  fi
  if [ "$reopen" = 1 ] && [ "$(meta_get "$id" state)" = done ] && [ "$(meta_get "$id" archived)" != 1 ] \
    && host_tmux_alive "$(meta_get "$id" host)" "minion-$id"; then
    host_run "$(meta_get "$id" host)" "$(meta_get "$id" task_dir)/status" <<'EOF' && meta_set "$id" state working
echo "$(date +%s) working: new message after done" >> "$1"
EOF
  fi
  worker_post "$id" "$text" steering
  # A headless worker that someone has taken over (or holds for an edit) gets
  # messages only when it is handed back: say so, so nobody waits on a reply.
  if [ "$(meta_get "$id" mode)" = headless ]; then
    local take q
    read -r _ take q <<EOF
$(task_live --fresh "$id")
EOF
    case "$take" in
      live) echo "queued for $id: it is taken over, so $(queued_note "$id" "$q")"; return ;;
      pending) echo "queued for $id: a take-over is starting, so it runs only after the user exits that session or runs: minion release $id"; return ;;
      editing) echo "queued for $id: it is on hold while the user edits its worktree (minion edit); it runs when the edit ends"; return ;;
    esac
  fi
  echo "sent to $id"
}

cmd_report() {  # <id> [--html [--open]] [--save [<path>] [--force]]
  local id=${1:-} html=0 open=0 save=0 dest="" force=0
  shift || true
  while [ $# -gt 0 ]; do
    case "$1" in
      --html) html=1 ;;
      --open) open=1 ;;
      --force) force=1 ;;
      --save)
        save=1
        case "${2:-}" in ""|--*) ;; *) dest=$2; shift ;; esac ;;
      *) die "report: unknown option $1" ;;
    esac
    shift
  done
  task_exists "$id" || die "usage: minion report <id> [--html [--open]] [--save [<path>] [--force]]"
  [ "$open" = 0 ] || [ "$html" = 1 ] || die "--open needs --html"
  [ "$force" = 0 ] || [ "$save" = 1 ] || die "--force needs --save"
  if [ "$save" = 1 ]; then
    local ext=md
    [ "$html" = 1 ] && ext=html
    dest=$(report_dest "$id" "$ext" "$dest" "$force") || exit 1
    if [ "$html" = 1 ]; then
      report_page "$id"
      cp "$TASKS_DIR/$id/report.html" "$dest.tmp.$$" || { rm -f "$dest.tmp.$$"; die "cannot write $dest"; }
    else
      ( cmd_report "$id" ) > "$dest.tmp.$$" || { rm -f "$dest.tmp.$$"; exit 1; }
    fi
    mv -f "$dest.tmp.$$" "$dest" || { rm -f "$dest.tmp.$$"; die "cannot write $dest"; }
    echo "$dest"
    [ "$open" = 1 ] && open_page "$dest"
    return 0
  fi
  if [ "$html" = 1 ]; then
    report_page "$id"
    echo "$TASKS_DIR/$id/report.html"
    [ "$open" = 1 ] && open_page "$TASKS_DIR/$id/report.html"
    return 0
  fi
  if [ -f "$TASKS_DIR/$id/report.md" ]; then cat "$TASKS_DIR/$id/report.md"; return; fi
  host_run "$(meta_get "$id" host)" "$(meta_get "$id" task_dir)/report.md" <<'EOF' || die "$id has no report yet"
cat "$1"
EOF
}

# Where `minion report --save` writes: <path> as a file, or <path>/<id>-report.<ext> when
# it is a directory; ~/Downloads/<id>-report.<ext> by default. Prints the absolute path;
# an existing file is refused unless --force.
report_dest() {  # <id> <ext> <path or ""> <force 0|1>
  local id=$1 ext=$2 dest=$3 force=$4 name="$1-report.$2"
  if [ -z "$dest" ]; then
    mkdir -p "$HOME/Downloads" || die "cannot create $HOME/Downloads"
    dest="$HOME/Downloads/$name"
  elif [ -d "$dest" ]; then
    dest="${dest%/}/$name"
  else
    case "$dest" in */) die "no such folder: $dest" ;; esac
  fi
  case "$dest" in /*) ;; *) dest="$PWD/$dest" ;; esac
  [ -d "$(dirname "$dest")" ] || die "no such folder: $(dirname "$dest")"
  [ -d "$dest" ] && die "$dest is a folder"
  [ -e "$dest" ] && [ "$force" = 0 ] && die "$dest already exists; add --force to overwrite it"
  echo "$dest"
}

# A research task's report page: copy the worker's report.html to $TASKS_DIR/<id>/report.html,
# fresh on every call while the task is live (the worker may rewrite it). A cleaned-up
# task keeps the copy `minion done` made. Pages over REPORT_PAGE_MAX bytes are refused.
REPORT_PAGE_MAX=5242880
report_page() {  # <id>
  local id=$1 out="$TASKS_DIR/$1/report.html" host rc=0
  if [ "$(meta_get "$id" archived)" = 1 ]; then
    [ -f "$out" ] || die "$id has no report page yet"
    return 0
  fi
  host=$(meta_get "$id" host)
  host_run "$host" "$(meta_get "$id" task_dir)/report.html" "$REPORT_PAGE_MAX" > "$out.tmp" <<'EOF' || rc=$?
[ -f "$1" ] || exit 3
[ "$(wc -c < "$1")" -le "$2" ] || exit 4
cat "$1"
EOF
  [ "$rc" = 0 ] && { mv "$out.tmp" "$out"; return 0; }
  rm -f "$out.tmp"
  # A task whose worker ran on the machine this home moved from: the page came
  # along in the record (minion home export); its task folder stayed there.
  [ "$rc" = 3 ] && [ -n "$(meta_get "$id" moved_from)" ] && [ -f "$out" ] && return 0
  case "$rc" in
    3) die "$id has no report page yet" ;;
    4) die "$id's report page is over 5 MB" ;;
    *) die "cannot reach host $host" ;;
  esac
}

# Open a file in the default browser.
open_page() {  # <path>
  local opener=xdg-open
  [ "$(uname -s)" = Darwin ] && opener=open
  command -v "$opener" >/dev/null 2>&1 || die "cannot open $1: no $opener here"
  "$opener" "$1" >/dev/null 2>&1 || die "$opener could not open $1"
}

# Merge one PR of a task, with the user's words approving that PR. A task with
# several PRs needs --pr; a stacked PR merges only after the PR it builds on, and
# only once it targets the task's base branch again.
cmd_merge() {  # <id> [--pr <n|url>] --approved "<user's words>"
  local id=${1:-} approved='' which='' n url out live st head base below
  shift || true
  while [ $# -gt 0 ]; do
    case "$1" in
      --approved) approved=${2:-}; shift 2 || die "--approved needs the user's words" ;;
      --pr) which=${2:-}; shift 2 || die "--pr needs a PR number or url" ;;
      *) die "merge: unknown option $1" ;;
    esac
  done
  task_exists "$id" || die "usage: minion merge <id> [--pr <n>] --approved \"<the user's words approving this PR>\""
  [ -n "$approved" ] || die "refusing to merge $id: pass --approved with the user's explicit approval for this PR"
  [ "$(pr_count "$id")" -gt 0 ] || die "$id has no PR recorded"
  if [ -n "$which" ]; then
    case "$which" in https://*) n=$(pr_num_for "$id" "$which") ;; *) n=$which ;; esac
    url=$(pr_url "$id" "$n"); [ -n "$url" ] || die "$id has no PR $which (minion status $id)"
  else
    set -- $(prs_open "$id")
    [ $# = 1 ] || die "$id has $# open PRs; say which one: minion merge $id --pr <n> --approved \"...\" (minion status $id lists them)"
    n=$1; url=$(pr_url "$id" "$n")
  fi
  need gh
  live=$(gh pr view "$url" --json state,headRefName,baseRefName -q '[.state, .headRefName, .baseRefName] | join(" ")' 2>&1) \
    || die "cannot read $url: $live"
  read -r st head base <<EOF
$live
EOF
  [ "$st" = OPEN ] || die "$url is $st, not open"
  pr_is_own "$id" "$n" "$head" "$(gh pr view "$url" --json headRefOid -q .headRefOid 2>/dev/null)" \
    || die "$url comes from $head, which is not one of $id's branches and not its worker's work; not merging it"
  if [ "$base" != "$(meta_get "$id" base)" ]; then
    below=$(pr_for_branch "$id" "$base")
    if [ -n "$below" ] && [ "$(meta_get "$id" "pr${below}_state")" != MERGED ]; then
      die "PR $n is stacked on PR $below ($(pr_url "$id" "$below")), which is not merged yet; merge PR $below first"
    fi
    die "PR $n targets $base, not $(meta_get "$id" base); the worker must rebase it and point it at $(meta_get "$id" base) before it is merged"
  fi
  meta_set "$id" "pr${n}_merge_approved" "$(printf '%s' "$approved" | tr '\n' ' ')"
  meta_set "$id" "pr${n}_merge_approved_at" "$(now)"
  log "merge $id PR $n $url approved: $approved"
  # shellcheck disable=SC2086
  if out=$(gh pr merge "$url" ${MERGE_FLAGS:---squash} 2>&1); then
    echo "merge requested for $url"; [ -n "$out" ] && echo "$out"
    return 0
  else
    die "merge of $url failed: $out"
  fi
}

# The landed-work check and cleanup, run on the task's host. check=1 only reports
# whether cleanup would go ahead ("ok" or "refuse: <why>").
done_run() {  # <id> <discard 0|1> <check 0|1>
  local id=$1
  {
    [ "$3" = 1 ] || cat "$MINION_ROOT/lib/usage.sh"
    cat <<'EOF'
wt=$1 kind=$2 discard=$3 session=$4 branch=$5 check=$6   # session: exact tmux target
if [ -d "$wt" ] && [ "$discard" != 1 ] && [ "$kind" = ship ]; then
  dirty=$(git -C "$wt" status --porcelain 2>/dev/null | head -n 3 | cut -c4- | tr '\n' ' ')
  [ -z "$dirty" ] || { echo "refuse: uncommitted or untracked files in $wt (${dirty% })"; exit 0; }
  git -C "$wt" fetch -q origin 2>/dev/null
  # Every branch of the task (minion/<id>, minion/<id>.2 ...), then whatever is checked out.
  for b in $(git -C "$wt" for-each-ref --format='%(refname:short)' "refs/heads/$branch" "refs/heads/$branch.*") HEAD; do
    if [ "$b" != HEAD ] && git -C "$wt" rev-parse -q --verify "refs/remotes/origin/$b" >/dev/null; then
      ahead=$(git -C "$wt" rev-list --count "origin/$b..$b")
      [ "$ahead" = 0 ] || { echo "refuse: $ahead commit(s) on $b not pushed"; exit 0; }
    else
      ahead=$(git -C "$wt" rev-list --count "$b" --not --remotes 2>/dev/null || echo 1)
      [ "$ahead" = 0 ] || { echo "refuse: $ahead commit(s) on $( [ "$b" = HEAD ] && echo 'the checked-out branch' || echo "$b") not on the remote"; exit 0; }
    fi
  done
fi
[ "$check" = 1 ] && { echo ok; exit 0; }
tmux kill-session -t "$session" 2>/dev/null
if [ -d "$wt" ]; then
  clone=$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  git -C "$wt" worktree remove --force "$wt" 2>/dev/null || rm -rf "$wt"
  case "$kind" in research|review) [ -n "$clone" ] && git --git-dir="$clone" branch -D "$branch" >/dev/null 2>&1 ;; esac
fi
echo ok
task_usage "$7" "$8" "$9" closed 2>/dev/null || echo null
EOF
  } | host_run "$(meta_get "$id" host)" "$(meta_get "$id" worktree)" "$(meta_get "$id" kind)" "$2" \
    "$(tmux_session "minion-$id")" "$(meta_get "$id" branch)" "$3" \
    "$(meta_get "$id" task_dir)" "$(meta_get "$id" agent)" "$(meta_get "$id" mode)"
}

cmd_done() {  # <id> [--discard]
  local id=${1:-} discard=0 host
  [ "${2:-}" = --discard ] && discard=1
  task_exists "$id" || die "usage: minion done <id> [--discard]"
  host=$(meta_get "$id" host)
  if [ "$(meta_get "$id" kind)" = research ] || [ "$(meta_get "$id" kind)" = review ]; then
    ( cmd_report "$id" ) > "$TASKS_DIR/$id/report.md.tmp" 2>/dev/null && mv "$TASKS_DIR/$id/report.md.tmp" "$TASKS_DIR/$id/report.md"
    rm -f "$TASKS_DIR/$id/report.md.tmp"
  fi
  # A research task's report page too; a missing page does not hold up cleanup.
  [ "$(meta_get "$id" kind)" = research ] && { ( cmd_report "$id" --html ) >/dev/null 2>&1 || true; }
  local verdict usage snapshot
  verdict=$(done_run "$id" "$discard" 0)
  case "${verdict%%$'\n'*}" in
    ok) usage=${verdict#*$'\n'}; snapshot="$TASKS_DIR/$id/usage.json"
        if [ "$usage" != null ] && [ "$usage" != "$verdict" ]; then
          printf '%s\n' "$usage" > "$snapshot.tmp.$$" && mv -f "$snapshot.tmp.$$" "$snapshot"
        fi
        [ -n "$(meta_get "$id" outcome)" ] || meta_set "$id" outcome "$(meta_get "$id" state)"
        meta_set "$id" archived 1; meta_set "$id" archived_at "$(now)"; meta_set "$id" state closed; log "cleaned up $id"; echo "cleaned up $id" ;;
    refuse:*) die "not cleaning up $id: ${verdict#refuse: } (use --discard only if that work should be thrown away)" ;;
    *) die "cleanup of $id failed: $verdict" ;;
  esac
}

# Bring back a task closed with `minion done`: recreate its worktree at the same
# path (so the agent's conversation, which Claude and Codex key by folder, is
# found again), restore its record, and resume the same conversation. The task
# folder (brief, status, report, a headless runner's state) was kept by done.
cmd_reopen() {  # <id>
  local id=${1:-} host wt tdir out rc state from
  [ -n "$id" ] && [ $# = 1 ] || die "usage: minion reopen <id>"
  task_exists "$id" || die "cannot reopen $id: its records are gone (deleted by minion prune, or never existed)"
  [ "$(meta_get "$id" archived)" = 1 ] || die "$id is not closed; nothing to reopen (if its session is gone: minion resume $id)"
  host=$(meta_get "$id" host)
  host_known "$host" || die "cannot reopen $id: its host $host is no longer registered"
  wt=$(meta_get "$id" worktree); tdir=$(meta_get "$id" task_dir)
  # The task folder and the conversation must both still be on the host.
  out=$(host_run "$host" "$(meta_get "$id" agent)" "$(meta_get "$id" mode)" "$wt" "$tdir" "$(meta_get "$id" session_uuid)" <<'EOF'
agent=$1 mode=$2 wt=$3 tdir=$4 sid=$5
[ -f "$tdir/brief.md" ] || { echo "gone: its task folder $tdir is gone"; exit 0; }
if [ "$mode" = headless ]; then
  [ -s "$tdir/hl.started" ] || { echo "gone: its conversation never started"; exit 0; }
  [ -s "$tdir/hl.sid" ] && sid=$(cat "$tdir/hl.sid")
fi
case "$agent" in
  (claude)
    # Claude keeps conversations per folder: the path with non-alphanumerics as "-".
    f="$HOME/.claude/projects/$(printf '%s' "$wt" | sed 's/[^a-zA-Z0-9]/-/g')/$sid.jsonl"
    [ -f "$f" ] || { echo "gone: its Claude conversation $f is gone"; exit 0; } ;;
  (codex)
    if [ "$mode" = headless ]; then
      sid=$(cat "$tdir/hl.sid" 2>/dev/null)   # Codex's thread id, from its first turn
      [ -n "$sid" ] && grep -rqsF -- "$sid" "$HOME/.codex/sessions" || { echo "gone: its Codex conversation ${sid:-(no thread id recorded)} is not in ~/.codex/sessions"; exit 0; }
    else
      grep -rqsF -- "\"cwd\":\"$wt\"" "$HOME/.codex/sessions" || { echo "gone: no Codex conversation for $wt in ~/.codex/sessions"; exit 0; }
    fi ;;
  (script:*) [ "$mode" = headless ] || [ -f "$tdir/.resumable" ] || { echo "gone: its conversation is gone"; exit 0; } ;;
  (*) echo "gone: minion cannot resume a $agent conversation"; exit 0 ;;
esac
echo ok
EOF
) || die "cannot reopen $id: cannot reach its host $host"
  case "$out" in ok) ;; gone:*) die "cannot reopen $id: ${out#gone: }" ;; *) die "cannot reopen $id: $out" ;; esac
  # The worktree, at the same path: from the task's branch if it is still here or on
  # the remote, a review's PR head fetched again, else a new branch from the base.
  local clone; clone=$(meta_get "$id" clone)
  [ -n "$clone" ] || clone="$(host_root "$host")/projects/$(meta_get "$id" project)"
  out=$(host_run "$host" "$clone" "$wt" "$(meta_get "$id" branch)" "$(meta_get "$id" base)" "$(meta_get "$id" review_pr)" <<'EOF'
clone=$1 wt=$2 branch=$3 base=$4 pr=$5
[ -d "$clone/.git" ] || { echo "its project clone $clone is gone" >&2; exit 3; }
[ -e "$wt" ] && { echo "$wt already exists" >&2; exit 3; }
git -C "$clone" worktree prune 2>/dev/null
git -C "$clone" fetch -q origin >&2 || true
if git -C "$clone" rev-parse -q --verify "refs/heads/$branch" >/dev/null; then
  git -C "$clone" worktree add -q "$wt" "$branch" >&2 && echo "its branch $branch"
elif git -C "$clone" rev-parse -q --verify "refs/remotes/origin/$branch" >/dev/null; then
  git -C "$clone" worktree add -q -b "$branch" "$wt" "origin/$branch" >&2 && echo "its branch $branch from the remote"
elif [ -n "$pr" ]; then
  git -C "$clone" fetch -q origin "+refs/pull/${pr##*/}/head:refs/heads/$branch" >&2 \
    && git -C "$clone" worktree add -q "$wt" "$branch" >&2 && echo "the PR's head, fetched again"
else
  git -C "$clone" worktree add -q -b "$branch" "$wt" "origin/$base" >&2 && echo "a new branch $branch from origin/$base (the old one is gone)"
fi
EOF
) && rc=0 || rc=$?
  [ "$rc" = 0 ] && [ -n "$out" ] || die "cannot reopen $id: could not recreate its worktree on $host"
  from=$out
  # Its state as it was when closed (done records it as outcome; a PR's merged/closed too).
  state=$(meta_get "$id" outcome)
  case "$state" in starting|working|paused|needs-decision|blocked|pr|ready|done|failed|merged) ;; *) state=done ;; esac
  meta_set "$id" archived 0; meta_set "$id" archived_at ''; meta_set "$id" outcome ''
  meta_set "$id" branches ''; meta_set "$id" dead_alerted ''; meta_set "$id" auto_resumes 0
  meta_set "$id" state "$state"
  start_worker_session "$id" auto || die "reopened $id's worktree and record, but could not start its session; try: minion resume $id"
  meta_set "$id" reopened_at "$(now)"
  log "reopened $id ($state, worktree from $from)"
  echo "reopened $id: worktree from $from; resumed its conversation (state: $state)"
}
