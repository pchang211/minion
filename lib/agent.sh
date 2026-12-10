# shellcheck shell=bash
# Agent adapters. Adding an agent means adding a case to each function.
#   claude          Claude Code (fixed --session-id so it can be resumed by id)
#   codex           Codex CLI (resumed with `codex resume --last` from the same folder)
#   script:<path>   runs `bash <path> <prompt>`; used by tests as a fake agent

agent_valid() {
  case "$1" in claude|codex|script:?*) return 0 ;; *) return 1 ;; esac
}

# uuidgen is missing on many Linux machines (it is in uuid-runtime); a pipe would
# hide that, so check it first.
new_uuid() {
  if command -v uuidgen >/dev/null 2>&1; then uuidgen | tr 'A-Z' 'a-z'
  elif [ -r /proc/sys/kernel/random/uuid ]; then cat /proc/sys/kernel/random/uuid
  else python3 -c 'import uuid; print(uuid.uuid4())'; fi
}

_model_flag() {  # <agent> <model>
  [ -n "$2" ] || return 0
  case "$1" in claude) printf ' --model %s' "$(shq "$2")" ;; codex) printf ' -m %s' "$(shq "$2")" ;; esac
}

_json_str() { printf '"%s"' "$(printf '%s' "$1" | sed 's/[\\"]/\\&/g')"; }

# Claude permission rules that let a review worker post its review without the
# auto-mode classifier second-guessing it: posting a COMMENT review on that one
# PR (and replies on it) is what the user set the task up to do. Allow rules
# resolve before the classifier. Scoped to the reviewed PR and to the draft files
# in the task folder; nothing else changes. Set AGENT_REVIEW_PR (the PR URL) and
# AGENT_TASK_DIR (start_worker_session does, for review tasks only).
_review_allow() {
  local url=${AGENT_REVIEW_PR:-} r n ep rules='' x
  [ -n "$url" ] || return 0
  r=${url#https://github.com/}; r=${r%/pull/*}; n=${url##*/}; ep="repos/$r/pulls/$n"
  for x in \
    "Bash(gh api $ep/reviews *)" \
    "Bash(gh api -X POST $ep/reviews *)" \
    "Bash(gh api --method POST $ep/reviews *)" \
    "Bash(gh api $ep/comments/*/replies *)" \
    "Bash(gh api -X POST $ep/comments/*/replies *)" \
    "Bash(gh api --method POST $ep/comments/*/replies *)" \
    "Bash(gh pr review $url --comment *)" \
    "Bash(gh pr comment $url *)" \
    ${AGENT_TASK_DIR:+"Edit(/$AGENT_TASK_DIR/review-*.json)"} \
    ${AGENT_TASK_DIR:+"Edit(/$AGENT_TASK_DIR/findings.json)"}; do
    rules="$rules${rules:+,}$(_json_str "$x")"
  done
  printf '"permissions":{"allow":[%s]}' "$rules"
}

# Flags every unattended session gets. minion types one-line doorbells into
# panes, so vim keybindings are off unless AGENT_VIM=1 (in vim normal mode the
# doorbell would run as vim commands). Codex also skips its startup update
# prompt, which would otherwise wait for a key press. Review workers running
# Claude also get the allow rules above (Codex runs without approvals or a
# sandbox under the default CODEX_FLAGS, so it needs nothing extra).
_session_flags() {  # <agent>
  local s='' allow
  case "$1" in
    claude)
      [ "${AGENT_VIM:-0}" = 1 ] || s='"editorMode":"normal"'
      allow=$(_review_allow); [ -n "$allow" ] && s="$s${s:+,}$allow"
      [ -z "$s" ] || printf ' --settings %s' "$(shq "{$s}")" ;;
    codex)
      printf ' -c check_for_update_on_startup=false'
      [ "${AGENT_VIM:-0}" = 1 ] || printf ' -c tui.vim_mode_default=false' ;;
  esac
}

# A fresh start with a first prompt.
# A worker's brief, sent as standing instructions with every launch and turn, so its
# rules hold after the agent compacts its conversation (a summary alone can drop
# them). Claude: appended to the system prompt, which Claude re-renders after a
# compaction. Codex: developer instructions, applied on every turn. The file is read
# when the command runs (on the worker's host). Set AGENT_BRIEF_FILE (start_worker_session
# does, for workers only) or pass the path.
_brief_flags() {  # <agent> [brief file]
  local f=${2:-${AGENT_BRIEF_FILE:-}}
  [ -n "$f" ] || return 0
  case "$1" in
    claude) printf ' --append-system-prompt-file %s' "$(shq "$f")" ;;
    codex) printf ' -c "developer_instructions=$(jq -Rs . < %s)"' "$(shq "$f")" ;;
  esac
}

agent_launch_cmd() {  # <agent> <session-uuid> <model> <prompt>
  local agent=$1 sid=$2 model=$3 prompt=$4
  case "$agent" in
    claude) printf 'claude --session-id %s%s%s%s %s %s' "$sid" "$(_model_flag claude "$model")" "$(_session_flags claude)" "$(_brief_flags claude)" "$CLAUDE_FLAGS" "$(shq "$prompt")" ;;
    codex) printf 'codex%s%s%s %s %s' "$(_model_flag codex "$model")" "$(_session_flags codex)" "$(_brief_flags codex)" "$CODEX_FLAGS" "$(shq "$prompt")" ;;
    script:*) printf 'bash %s %s' "$(shq "${agent#script:}")" "$(shq "$prompt")" ;;
    *) die "unknown agent '$agent'" ;;
  esac
}

# Reopen the earlier conversation (run in the same folder), optionally with a prompt.
agent_resume_cmd() {  # <agent> <session-uuid> <model> [prompt]
  local p=''; [ -n "${4:-}" ] && p=" $(shq "$4")"
  case "$1" in
    claude) printf 'claude --resume %s%s%s%s %s%s' "$2" "$(_model_flag claude "$3")" "$(_session_flags claude)" "$(_brief_flags claude)" "$CLAUDE_FLAGS" "$p" ;;
    codex) printf 'codex resume --last%s%s%s %s%s' "$(_model_flag codex "$3")" "$(_session_flags codex)" "$(_brief_flags codex)" "$CODEX_FLAGS" "$p" ;;
    script:*) printf 'bash %s%s' "$(shq "${1#script:}")" "$p" ;;
    *) printf '(no resume for %s)' "$1" ;;
  esac
}

# Shell test, run inside the session's folder on its host, that succeeds when
# there is an earlier conversation to resume.
agent_has_session_test() {  # <agent> <session-uuid>
  case "$1" in
    # Claude keeps sessions per folder, named by the path with non-alphanumerics as "-".
    claude) printf 'ls "$HOME/.claude/projects/$(pwd -P | sed "s/[^a-zA-Z0-9]/-/g")/%s.jsonl" >/dev/null 2>&1' "$2" ;;
    # Codex records the working folder in each session log.
    codex) printf 'grep -rqsF -- "\\"cwd\\":\\"$PWD\\"" "$HOME/.codex/sessions"' ;;
    script:*) printf '[ -f "$MINION_TASK_DIR/.resumable" ]' ;;
    *) printf 'false' ;;
  esac
}

# Pre-trust folders minion created, in the agent's own config on that host.
agent_trust() {  # <host> <agent> <dir>...
  [ "${TRUST_MINION_FOLDERS:-1}" = 1 ] || return 0
  case "$2" in claude|codex) ;; *) return 0 ;; esac
  host_run "$@" < "$MINION_ROOT/lib/host-trust.sh" || warn "could not pre-trust $3 for $2 on $1"
}

# The command a tmux session runs: resume when possible (mode=auto), else start fresh.
agent_start_cmd() {  # <mode auto|fresh> <agent> <uuid> <model> <fresh-prompt> <resume-prompt>
  local mode=$1 agent=$2 uuid=$3 model=$4 fresh resume
  fresh=$(agent_launch_cmd "$agent" "$uuid" "$model" "$5")
  [ "$mode" = fresh ] && { printf '%s' "$fresh"; return; }
  resume=$(agent_resume_cmd "$agent" "$uuid" "$model" "$6")
  printf 'if %s; then %s; else %s; fi' "$(agent_has_session_test "$agent" "$uuid")" "$resume" "$fresh"
}

# Settings for lib/host-runner.sh (headless workers), as shell assignments.
# @SID@ is replaced by the runner with the conversation id (Codex's comes from its first turn).
agent_headless_env() {  # <agent> <session-uuid> <model> <first-prompt> [brief file]
  local agent=$1 sid=$2 model=$3 first next take m b
  m=$(_model_flag "$agent" "$model"); b=$(_brief_flags "${agent%%:*}" "${5:-}")
  case "$agent" in
    claude)
      first="claude -p --session-id $sid --output-format stream-json --verbose$m$(_session_flags claude)$b $CLAUDE_FLAGS"
      next="claude -p --resume @SID@ --output-format stream-json --verbose$m$(_session_flags claude)$b $CLAUDE_FLAGS"
      take="claude --resume @SID@$m$(_session_flags claude)$b $CLAUDE_FLAGS" ;;
    codex)
      first="codex exec --json$m -c check_for_update_on_startup=false$b $CODEX_FLAGS"
      next="codex exec resume --json$m -c check_for_update_on_startup=false$b $CODEX_FLAGS @SID@"
      take="codex resume @SID@$m$(_session_flags codex)$b $CODEX_FLAGS" ;;
    script:*)
      first="env MINION_TURN=first bash $(shq "${agent#script:}")"
      next="env MINION_TURN=next bash $(shq "${agent#script:}")"
      take="bash $(shq "${agent#script:}") --take" ;;
    *) die "unknown agent '$agent'" ;;
  esac
  printf 'HL_AGENT=%s\nHL_SID=%s\nHL_FIRST=%s\nHL_NEXT=%s\nHL_TAKE=%s\nHL_FIRST_PROMPT=%s\n' \
    "$(shq "${agent%%:*}")" "$(shq "$sid")" "$(shq "$first")" "$(shq "$next")" "$(shq "$take")" "$(shq "$4")"
}
