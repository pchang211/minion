# shellcheck shell=bash
# minion doctor: is this machine, and each host, ready to run minion work?
#
# This machine (where the supervisor, watcher and web page run): the tools minion
# itself needs, the supervisor's agent, `coder` when Coder hosts exist, and, with
# Slack on, whether the bridge is running and connected (state/slack.health).
# Each host (local, or a Coder workspace reached the same way spawn reaches it):
#   - reachable, and its minion folder writable
#   - tmux, git; jq and python3 (warnings unless Codex needs jq)
#   - each agent that may run there is installed and logged in
#   - the agents and gh are also found from inside a tmux session started the way
#     minion starts workers (PATH and GH_TOKEN can differ there)
#   - gh installed and logged in (PRs)
#   - each project whose default host it is: the existing checkout (clone=) is
#     there, or the repo can be read from the host; push access on GitHub
# Exit status: 0 when nothing failed (warnings allowed), 1 otherwise.

DOCTOR_FAILS=0

doctor_print() {  # reads "ok|warn|fail<TAB>text" lines
  local level text
  while IFS="$(printf '\t')" read -r level text; do
    case "$level" in
      ok) printf '  ok    %s\n' "$text" ;;
      warn) printf '  WARN  %s\n' "$text" ;;
      fail) printf '  FAIL  %s\n' "$text"; DOCTOR_FAILS=$((DOCTOR_FAILS + 1)) ;;
      *) [ -n "$level$text" ] && printf '        %s %s\n' "$level" "$text" ;;
    esac
  done
}

# Agents that may run on a host: the worker default, each project's agent=, and
# (on this machine) the supervisor's. Test agents (script:...) are skipped.
doctor_agents() {  # <host>
  local host=$1 list=" $WORKER_AGENT " name
  [ "$host" = local ] && list="$list $SUPERVISOR_AGENT "
  for name in $(doctor_projects "$host"); do
    project_load "$name" && [ -n "$P_AGENT" ] && list="$list $P_AGENT "
  done
  printf '%s\n' $list | grep -E '^(claude|codex)$' | sort -u | tr '\n' ' '
}

doctor_projects() {  # <host> -> names of projects whose default host it is
  [ -f "$MINION_HOME/projects.conf" ] || return 0
  awk -v h="$1" '$0 !~ /^#/ && NF >= 2 { d = (NF >= 3 && $3 != "-") ? $3 : "local"; if (d == h) print $1 }' "$MINION_HOME/projects.conf"
}

# Checks on the machine running minion itself.
doctor_control() {
  local c out m
  out=$(
    for c in tmux git jq; do
      if command -v "$c" >/dev/null 2>&1; then printf 'ok\t%s: %s\n' "$c" "$(command -v "$c")"
      else printf 'fail\t%s is not installed (minion needs it on this machine)\n' "$c"; fi
    done
    if command -v python3 >/dev/null 2>&1; then printf 'ok\tpython3: %s\n' "$(command -v python3)"
    elif [ "$WEB_ENABLED" = 1 ]; then printf 'warn\tpython3 is not installed: the web page cannot start (WEB_ENABLED=1)\n'; fi
    if ! command -v gh >/dev/null 2>&1; then printf 'warn\tgh is not installed: the watcher cannot follow PRs, and minion merge cannot merge\n'
    elif gh auth status >/dev/null 2>&1; then printf 'ok\tgh is logged in (PR babysitting and merges)\n'
    else printf 'warn\tgh is not logged in: the watcher cannot follow PRs (gh auth login)\n'; fi
    if [ -n "$(grep -v '^#' "$MINION_HOME/hosts.conf" 2>/dev/null | grep -E 'coder:')" ]; then
      if command -v coder >/dev/null 2>&1; then printf 'ok\tcoder: %s\n' "$(command -v coder)"
      else printf 'fail\tcoder is not installed, but Coder hosts are registered\n'; fi
    fi
    if [ "$SLACK_ENABLED" = 1 ]; then
      if [ -n "${SLACK_BOT_TOKEN:-}" ] && [ -n "${SLACK_APP_TOKEN:-}" ] && [ -n "${SLACK_OWNER_ID:-}" ]; then printf 'ok\tSlack tokens and owner are set\n'
      else printf 'fail\tSlack is enabled but SLACK_BOT_TOKEN, SLACK_APP_TOKEN (secrets) or SLACK_OWNER_ID (config) is missing\n'; fi
      # shellcheck disable=SC2086
      if ${SLACK_PYTHON:-python3} -c 'import slack_sdk' >/dev/null 2>&1; then printf 'ok\tthe Slack bridge can run (%s has slack_sdk)\n' "${SLACK_PYTHON:-python3}"
      else printf 'fail\tSlack is enabled but %s cannot import slack_sdk (pip install slack_sdk, or set SLACK_PYTHON)\n' "${SLACK_PYTHON:-python3}"; fi
      slack_bridge_health
      if [ -n "${SLACK_DM_KINDS:-}" ] && [ ! -s "$STATE_DIR/slack.dm" ]; then
        printf 'warn\tyour Slack DM with the bot is not known yet, so reviews cannot message you there (the bridge opens it when it starts: minion up)\n'
      fi
    fi
    if m=$(home_moved_to); then printf 'warn\tthis home moved to %s on %s: minion up refuses to start it here (minion home claim)\n' "${m%%|*}" "${m#*|}"; fi
    agent_valid "$SUPERVISOR_AGENT" || printf 'fail\tSUPERVISOR_AGENT=%s is not claude, codex or script:<path>\n' "$SUPERVISOR_AGENT"
    agent_valid "$WORKER_AGENT" || printf 'fail\tWORKER_AGENT=%s is not claude, codex or script:<path>\n' "$WORKER_AGENT"
  )
  doctor_print <<< "$out"
}

doctor_host() {  # <host>
  local host=$1 root specs='' name out
  if ! host_known "$host"; then doctor_print <<< "$(printf 'fail\tno host %s (minion hosts)' "$host")"; return; fi
  if [ "$host" = local ]; then root=$LOCAL_HOST_ROOT
  else root='~/.minion-host'   # expanded on the host; host_root would die if unreachable
  fi
  for name in $(doctor_projects "$host"); do
    project_load "$name" || continue
    specs="$specs$name|$P_URL|$P_CLONE
"
  done
  out=$(host_run "$host" "$root" "$(doctor_agents "$host")" "$specs" <<'EOF' 2>&1
root=$1 agents=$2 specs=$3
say() { printf '%s\t%s\n' "$1" "$2"; }
case "$root" in ("~/"*) root="$HOME/${root#\~/}" ;; esac   # (pattern): bash 3.2 misreads a bare ) inside $( )
say ok "reached $(hostname 2>/dev/null || echo host) as $(id -un 2>/dev/null)"
if mkdir -p "$root" 2>/dev/null && [ -w "$root" ]; then say ok "minion folder $root is writable"
else say fail "cannot create or write the minion folder $root"; fi
for c in tmux git; do
  if command -v "$c" >/dev/null 2>&1; then say ok "$c: $(command -v "$c")"; else say fail "$c is not installed"; fi
done
if command -v jq >/dev/null 2>&1; then say ok "jq: $(command -v jq)"
else
  case " $agents " in (*" codex "*) say fail "jq is not installed: headless Codex workers need it to continue their conversation" ;;
    (*) say warn "jq is not installed: worker transcripts show raw JSON" ;; esac
fi
if command -v python3 >/dev/null 2>&1; then say ok "python3: $(command -v python3)"
else
  case " $agents " in (*" claude "*) say warn "python3 is not installed: minion cannot pre-trust worker folders, so interactive Claude workers stop at the trust dialog" ;; esac
fi
for a in $agents; do
  if ! command -v "$a" >/dev/null 2>&1; then say fail "$a is not installed"; continue; fi
  case "$a" in
    (claude)
      if claude auth status 2>/dev/null | grep -q '"loggedIn": *true'; then say ok "claude is installed and logged in ($(claude --version 2>/dev/null | head -n 1))"
      else say fail "claude is not logged in (run claude, then /login)"; fi ;;
    (codex)
      st=$(codex login status 2>&1)
      if printf '%s' "$st" | grep -qi 'logged in' && ! printf '%s' "$st" | grep -qi 'not logged'; then say ok "codex is installed and logged in"
      else say fail "codex is not logged in (codex login)"; fi ;;
  esac
done
gh_ok=0
if ! command -v gh >/dev/null 2>&1; then say warn "gh is not installed: workers cannot open PRs"
elif gh auth status >/dev/null 2>&1; then gh_ok=1; say ok "gh is logged in"
else say warn "gh is not logged in: workers cannot open PRs (gh auth login)"; fi

# Workers run inside tmux, whose environment can differ from this shell's.
if command -v tmux >/dev/null 2>&1; then
  probe="$root/.doctor-$$"; s="minion-doctor-$$"
  tmux new-session -d -s "$s" -x 80 -y 10 "for c in $agents gh; do command -v \$c >/dev/null 2>&1 && echo \"\$c found\"; done > '$probe.tmp' 2>&1; gh auth status >/dev/null 2>&1 && echo 'gh-auth ok' >> '$probe.tmp'; mv '$probe.tmp' '$probe'" 2>/dev/null
  i=0; while [ ! -f "$probe" ] && [ $i -lt 40 ]; do sleep 0.25; i=$((i + 1)); done
  tmux kill-session -t "=$s" 2>/dev/null
  if [ ! -f "$probe" ]; then say fail "could not run a command inside a tmux session"
  else
    bad=''
    for a in $agents; do
      command -v "$a" >/dev/null 2>&1 && ! grep -q "^$a found" "$probe" && bad="$bad $a"
    done
    if [ -z "$agents" ]; then :
    elif [ -n "$bad" ]; then say fail "inside tmux sessions,$bad cannot be found (tmux's PATH differs from your shell's; set PATH in ~/.profile or ~/.zshenv)"
    else say ok "agents are found inside tmux sessions"; fi
    if [ "$gh_ok" = 1 ]; then
      if grep -q '^gh-auth ok' "$probe"; then say ok "gh is logged in inside tmux sessions"
      else say warn "gh is logged in here but not inside tmux sessions (e.g. GH_TOKEN is not passed to tmux): workers cannot open PRs"; fi
    fi
    rm -f "$probe"
  fi
fi

printf '%s' "$specs" | while IFS='|' read -r name url clone; do
  [ -n "$name" ] || continue
  if [ -n "$clone" ]; then
    case "$clone" in ("~") clone=$HOME ;; ("~/"*) clone="$HOME/${clone#\~/}" ;; esac
    if [ -d "$clone/.git" ]; then say ok "project $name: uses the existing checkout $clone"
    else say fail "project $name: no git checkout at $clone (its clone= setting)"; fi
  elif [ -d "$root/projects/$name/.git" ]; then say ok "project $name: has its clone in $root/projects/$name"
  elif GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes" git ls-remote -q "$url" HEAD >/dev/null 2>&1; then
    say ok "project $name: $url is readable (cloned on first spawn)"
  else say fail "project $name: cannot read $url from this host (credentials or network)"; fi
  repo=$(printf '%s' "$url" | sed -nE 's#^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)([^/]+/[^/]+)$#\2#p' | sed 's/\.git$//')
  if [ -n "$repo" ] && [ "$gh_ok" = 1 ]; then
    perm=$(gh repo view "$repo" --json viewerPermission -q .viewerPermission 2>/dev/null)
    case "$perm" in
      (ADMIN|MAINTAIN|WRITE) say ok "project $name: gh can push to $repo ($perm)" ;;
      ('') say warn "project $name: could not check push access to $repo" ;;
      (*) say fail "project $name: gh has only $perm access to $repo; workers cannot push" ;;
    esac
  fi
done
EOF
)
  if ! printf '%s\n' "$out" | grep -q "^ok$(printf '\t')reached"; then
    doctor_print <<< "$(printf 'fail\tcannot reach the host (%s)%s' "$(host_transport "$host" 2>/dev/null)" \
      "$( [ -n "$out" ] && printf ': %s' "$(printf '%s' "$out" | tail -n 2 | tr '\n' ' ' | cut -c1-200)")")"
    return
  fi
  doctor_print <<< "$(printf '%s\n' "$out" | grep "$(printf '\t')")"
}

cmd_doctor() {  # [<host>...]
  local host hosts before
  hosts="$*"
  [ -n "$hosts" ] || hosts="local $(grep -v '^#' "$MINION_HOME/hosts.conf" 2>/dev/null | awk 'NF { print $1 }' | tr '\n' ' ')"
  [ -d "$MINION_HOME" ] || { echo "no minion home at $MINION_HOME (minion init)"; return 1; }
  echo "== this machine (supervisor, watcher, web page)"
  doctor_control
  local summary=" this-machine:ready"; [ "$DOCTOR_FAILS" = 0 ] || summary=" this-machine:not-ready"
  for host in $hosts; do
    echo; echo "== host $host"
    before=$DOCTOR_FAILS
    doctor_host "$host"
    if [ "$DOCTOR_FAILS" = "$before" ]; then summary="$summary $host:ready"; else summary="$summary $host:not-ready"; fi
  done
  echo
  for host in $summary; do
    case "$host" in
      this-machine:ready) echo "this machine is ready" ;;
      this-machine:*) echo "this machine is NOT ready (see FAIL lines)" ;;
      *:ready) echo "host ${host%:ready} is ready" ;;
      *) echo "host ${host%:not-ready} is NOT ready (see FAIL lines)" ;;
    esac
  done
  [ "$DOCTOR_FAILS" = 0 ]
}
