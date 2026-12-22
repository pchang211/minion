# shellcheck shell=bash
# minion home: move this minion home to another machine (e.g. a Coder workspace,
# so minion keeps answering while a laptop sleeps), and keep two machines from
# running the same home at once.
#
#   export   bundle what moves: config, secrets, projects.conf, hosts.conf, the
#            supervisor's folder (notes.md, unread inbox), its conversation id and
#            Claude transcript, Slack state, task records and reports. Not:
#            worktrees, clones, logs, caches.
#   import   unpack a bundle on the new machine, rewrite machine-specific paths,
#            turn the new machine's own host entry into "local", list what is left
#            to fix by hand.
#   move     stop here, export, copy over coder ssh or ssh, import there, and mark
#            this home as moved, so `minion up` here refuses to start it again.
#   claim    clear that mark (run minion here again).
#
# Running workers never move: a worker on this machine stays here, so moving
# refuses while one is unfinished (--force moves anyway, leaving it behind).
# Workers on Coder hosts keep running; the new home picks them up.

HOME_BUNDLE_FORMAT=1

phys_dir() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"; }

# Where Claude keeps a conversation: per folder, named by the physical path with
# non-alphanumerics as "-" (the same rule as agent_has_session_test).
claude_transcript() {  # <folder> <uuid>
  printf '%s/.claude/projects/%s/%s.jsonl\n' "$HOME" "$(phys_dir "$1" | sed 's/[^a-zA-Z0-9]/-/g')" "$2"
}

# "<where it moved>|<when>" once this home was moved away, else nothing.
home_moved_to() {
  [ -s "$STATE_DIR/moved-to" ] || return 1
  printf '%s|%s\n' "$(sed -n 1p "$STATE_DIR/moved-to")" "$(sed -n 2p "$STATE_DIR/moved-to")"
}

# A home with nothing in it yet (what `minion init`, e.g. from install.sh, leaves):
# importing over it needs no --force.
home_is_empty() {
  [ -z "$(task_ids)" ] || return 1
  [ ! -s "$STATE_DIR/supervisor.uuid" ] || return 1
  ! grep -qv '^#' "$MINION_HOME/projects.conf" 2>/dev/null || return 1
  ! grep -qv '^#' "$MINION_HOME/hosts.conf" 2>/dev/null
}

home_running() {  # prints the minion sessions running on this machine's tmux server
  local s
  for s in "$SUP_SESSION" "$WATCH_SESSION" "$WEB_SESSION" "$SLACK_SESSION"; do
    tmux has-session -t "$(tmux_session "$s")" 2>/dev/null && printf '%s ' "$s"
  done
  return 0
}

# Unfinished tasks, one line each: "<id> <host> here|coder|target|remote". here:
# its worker runs on this machine and cannot move; coder: it runs on this machine,
# a Coder workspace the new home reaches as a host (it keeps running); target: on
# the host the home moves to (it becomes a local task there); remote: on another
# host (keeps running).
home_live_tasks() {  # [<target host name>]
  local id h
  for id in $(task_ids); do
    task_is_live "$id" || continue
    h=$(meta_get "$id" host)
    if [ "$h" = local ] && [ -n "${CODER_WORKSPACE_NAME:-}" ]; then echo "$id $h coder"
    elif [ "$h" = local ]; then echo "$id $h here"
    elif [ -n "${1:-}" ] && [ "$h" = "$1" ]; then echo "$id $h target"
    else echo "$id $h remote"; fi
  done
}

# Report unfinished tasks; fails when one runs on this machine (unless forced).
home_check_live() {  # <target host name or ""> <force 0|1>
  local lines id h where here=0
  lines=$(home_live_tasks "$1")
  [ -n "$lines" ] || { echo "no unfinished tasks"; return 0; }
  echo "unfinished tasks:"
  while read -r id h where; do
    case "$where" in
      here) here=1; echo "  $id: its worker runs on this machine and cannot move; finish it first (or close it: minion done $id)" ;;
      coder) echo "  $id: runs on this Coder workspace ($CODER_WORKSPACE_NAME) and keeps running; the new home reaches it over coder ssh" ;;
      target) echo "  $id: runs on $h, where the home is going; it keeps running there as a local task" ;;
      remote) echo "  $id: runs on $h and keeps running; the new home follows it (coder must be logged in there)" ;;
    esac
  done <<EOF
$lines
EOF
  [ "$here" = 0 ] && return 0
  if [ "$2" = 1 ]; then
    echo "moving anyway (--force): the tasks above that run on this machine are left behind"
    return 0
  fi
  echo "finish the tasks that run on this machine first, or add --force to move without them" >&2
  return 1
}

# Write a bundle of this home to <out> (mode 600).
home_export() {  # <out file> <target host name or "">
  local out=$1 stage b id h td f uuid src
  stage=$(mktemp -d "${TMPDIR:-/tmp}/minion-export.XXXXXX") || die "cannot make a temporary folder"
  b="$stage/minion-home"
  mkdir -p "$b/home/state" "$b/home/tasks" "$b/conversation"
  for f in config secrets projects.conf hosts.conf; do
    [ -f "$MINION_HOME/$f" ] && cp -p "$MINION_HOME/$f" "$b/home/$f"
  done
  if [ -d "$SUP_DIR" ]; then
    cp -R "$SUP_DIR" "$b/home/supervisor"
    rm -rf "$b/home/supervisor/inbox/handled"
  fi
  for id in $(task_ids); do
    cp -R "$TASKS_DIR/$id" "$b/home/tasks/$id"
    find "$b/home/tasks/$id" -name '*.tmp*' -exec rm -f {} + 2>/dev/null
    # A local worker's report lives in its task folder under host/, which stays
    # here; copy it into the record, where minion report looks first.
    h=$(meta_get "$id" host); td=$(meta_get "$id" task_dir)
    if [ "$h" = local ] && [ -n "$td" ]; then
      for f in report.md report.html; do
        [ -f "$td/$f" ] && cp -p "$td/$f" "$b/home/tasks/$id/$f"
      done
    fi
  done
  for f in supervisor.uuid slack.dm slack.flagged; do
    [ -f "$STATE_DIR/$f" ] && cp -p "$STATE_DIR/$f" "$b/home/state/$f"
  done
  [ ! -d "$STATE_DIR/review-approvals" ] || cp -R "$STATE_DIR/review-approvals" "$b/home/state/"
  uuid=$(cat "$STATE_DIR/supervisor.uuid" 2>/dev/null)
  if [ "$SUPERVISOR_AGENT" = claude ] && [ -n "$uuid" ]; then
    src=$(claude_transcript "$SUP_DIR" "$uuid")
    [ -f "$src" ] && cp "$src" "$b/conversation/$uuid.jsonl"
  fi
  {
    printf 'format=%s\ncreated=%s\nfrom_machine=%s\nfor=%s\n' "$HOME_BUNDLE_FORMAT" "$(now)" "$(uname -n)" "$2"
    printf 'from_home=%s\nfrom_home_phys=%s\n' "$MINION_HOME" "$(phys_dir "$MINION_HOME")"
    printf 'from_user_home=%s\nfrom_user_home_phys=%s\n' "$HOME" "$(phys_dir "$HOME")"
    printf 'supervisor_agent=%s\nsupervisor_uuid=%s\n' "$SUPERVISOR_AGENT" "$uuid"
    printf 'from_coder_ws=%s\n' "${CODER_WORKSPACE_NAME:-}"
  } > "$b/MANIFEST"
  ( umask 077; cd "$stage" && COPYFILE_DISABLE=1 tar -czf "$out.tmp.$$" minion-home ) \
    || { rm -rf "$stage" "$out.tmp.$$"; die "could not write $out"; }
  rm -rf "$stage"
  chmod 600 "$out.tmp.$$" && mv "$out.tmp.$$" "$out" || die "could not write $out"
}

# Mark this home as moved away: `minion up` here refuses to start it.
home_mark_moved() {  # <where>
  mkdir -p "$STATE_DIR"
  printf '%s\n%s\n' "$1" "$(date '+%Y-%m-%d %H:%M %Z')" > "$STATE_DIR/moved-to"
}

cmd_home_export() {  # [--out <file>] [--force] [--moving-to <where>]
  local out='' force=0 to='' t
  while [ $# -gt 0 ]; do
    case "$1" in
      --out) out=${2:-}; [ -n "$out" ] || die "--out needs a file"; shift 2 ;;
      --force) force=1; shift ;;
      --moving-to) to=${2:-}; [ -n "$to" ] || die "--moving-to needs the machine's name"; shift 2 ;;
      *) die "usage: minion home export [--out <file>] [--force] [--moving-to <where>]" ;;
    esac
  done
  if [ -n "$to" ] && t=$(home_moved_to); then die "this home already moved to ${t%%|*} on ${t#*|} (minion home claim first)"; fi
  [ -f "$MINION_HOME/config" ] || die "no minion home at $MINION_HOME"
  need tar
  [ -n "$out" ] || out="$PWD/minion-home-$(date '+%Y%m%d-%H%M%S').tgz"
  case "$out" in /*) ;; *) out="$PWD/$out" ;; esac
  [ -e "$out" ] && die "$out already exists"
  home_check_live "" "$force" || exit 1
  if [ -n "$to" ]; then
    echo "stopping minion here"
    ( cmd_down ) || true
  elif [ -n "$(home_running)" ]; then
    echo "note: minion is running here ($(home_running | sed 's/ $//')); stop it (minion down) before you start the copy elsewhere, so only one machine answers"
  fi
  home_export "$out" ""
  echo "wrote $out"
  echo "it holds your secrets (Slack tokens): keep it private, copy it only to your own machines, and delete it once imported"
  if [ -n "$to" ]; then
    home_mark_moved "$to"
    echo "marked this home as moved to $to: minion up here refuses to start it (minion home claim undoes that)"
  fi
}

# Read one key from a bundle's MANIFEST.
manifest_get() { sed -n "s/^$2=//p" "$1/MANIFEST" | tail -n 1; }

# Rewrite path prefixes in key=value lines (task records): every value that is, or
# starts with, an old prefix gets the new one. Pairs come from REWRITE_PAIRS:
# lines of "<old>\t<new>", checked in order.
rewrite_meta_paths() {  # <meta file>
  REWRITE_PAIRS=$REWRITE_PAIRS awk '
    BEGIN { n = split(ENVIRON["REWRITE_PAIRS"], lines, "\n")
            for (i = 1; i <= n; i++) { t = index(lines[i], "\t"); if (t > 1) { np++; o[np] = substr(lines[i], 1, t - 1); w[np] = substr(lines[i], t + 1) } } }
    { e = index($0, "=")
      if (e > 0) { k = substr($0, 1, e); v = substr($0, e + 1)
        for (i = 1; i <= np; i++) if (v == o[i] || index(v, o[i] "/") == 1) { v = w[i] substr(v, length(o[i]) + 1); break }
        print k v } else print }' "$1" > "$1.tmp.$$" && mv "$1.tmp.$$" "$1"
}

cmd_home_import() {  # <file> [--force] [--this-host <name>]
  local from file='' force=0 th='' th_flag=0 stage b bak='' id h line tok name rest t ws clone fixes='' behind='' uuid dest
  while [ $# -gt 0 ]; do
    case "$1" in
      --force) force=1; shift ;;
      --this-host) th=${2:-}; th_flag=1; [ -n "$th" ] || die "--this-host needs a host name"; shift 2 ;;
      -*) die "usage: minion home import <file> [--force] [--this-host <name>]" ;;
      *) [ -z "$file" ] || die "usage: minion home import <file> [--force] [--this-host <name>]"; file=$1; shift ;;
    esac
  done
  [ -n "$file" ] || die "usage: minion home import <file> [--force] [--this-host <name>]"
  [ -f "$file" ] || die "no such file: $file"
  need tar
  [ -z "$(home_running)" ] || die "minion is running here ($(home_running | sed 's/ $//')); stop it first: minion down"
  if [ -e "$MINION_HOME" ] && ! home_is_empty; then
    [ "$force" = 1 ] || die "$MINION_HOME already holds a minion home with projects, hosts or tasks; add --force to replace it (it is kept aside as a backup)"
    bak="$MINION_HOME.replaced-$(date '+%Y%m%d-%H%M%S')"
  fi
  stage=$(mktemp -d "${TMPDIR:-/tmp}/minion-import.XXXXXX") || die "cannot make a temporary folder"
  # GNU tar may warn about macOS extended headers; only a failure matters.
  if ! tar -xzf "$file" -C "$stage" 2> "$stage.err"; then
    cat "$stage.err" >&2; rm -rf "$stage" "$stage.err"; die "cannot unpack $file"
  fi
  rm -f "$stage.err"
  b="$stage/minion-home"
  [ "$(manifest_get "$b" format 2>/dev/null)" = "$HOME_BUNDLE_FORMAT" ] || { rm -rf "$stage"; die "$file is not a minion home bundle (minion home export)"; }
  from=$(manifest_get "$b" from_machine)

  # This machine's own entry in the moved hosts.conf: --this-host, else the
  # Coder workspace we are in (Coder sets CODER_WORKSPACE_NAME).
  if [ "$th_flag" = 0 ] && [ -n "${CODER_WORKSPACE_NAME:-}" ] && [ -f "$b/home/hosts.conf" ]; then
    th=$(awk -v w="coder:$CODER_WORKSPACE_NAME" '$0 !~ /^#/ && $2 == w { print $1; exit }' "$b/home/hosts.conf")
  fi
  if [ -n "$th" ] && ! awk -v n="$th" '$0 !~ /^#/ && $1 == n { f = 1 } END { exit !f }' "$b/home/hosts.conf" 2>/dev/null; then
    rm -rf "$stage"; die "the moved home has no host $th (its hosts: $(grep -v '^#' "$b/home/hosts.conf" 2>/dev/null | awk 'NF { printf "%s ", $1 }'))"
  fi

  if [ -n "$bak" ]; then mv "$MINION_HOME" "$bak" || { rm -rf "$stage"; die "cannot move $MINION_HOME aside"; }; fi
  mkdir -p "$MINION_HOME"
  cp -R "$b/home/." "$MINION_HOME/" || { rm -rf "$stage"; die "could not copy the home into $MINION_HOME"; }
  [ -f "$MINION_HOME/secrets" ] && chmod 600 "$MINION_HOME/secrets"
  mkdir -p "$TASKS_DIR" "$SUP_DIR/inbox/handled" "$STATE_DIR" "$LOCAL_HOST_ROOT"
  rm -f "$STATE_DIR/moved-to" "$STATE_DIR"/hostroot.* "$STATE_DIR"/live.*
  cp "$MINION_ROOT/templates/AGENTS.supervisor.md" "$SUP_DIR/AGENTS.md"
  [ -f "$SUP_DIR/CLAUDE.md" ] || printf '@AGENTS.md\n' > "$SUP_DIR/CLAUDE.md"

  # A home that ran on a Coder workspace: that workspace becomes a host here, so
  # its local workers keep running and stay reachable over coder ssh.
  local fws fh=''
  fws=$(manifest_get "$b" from_coder_ws)
  if [ -n "$fws" ] && [ "$fws" != "${CODER_WORKSPACE_NAME:-}" ]; then
    fh=$(awk -v w="coder:$fws" '$0 !~ /^#/ && $2 == w { print $1; exit }' "$MINION_HOME/hosts.conf" 2>/dev/null)
    if [ -z "$fh" ]; then
      fh=$(printf '%s' "$fws" | tr 'A-Z_.' 'a-z--')
      valid_id "$fh" && ! conf_lookup "$MINION_HOME/hosts.conf" "$fh" >/dev/null || fh="ws-$(printf '%s' "$fh" | tr -cd 'a-z0-9-')"
      printf '%s coder:%s\n' "$fh" "$fws" >> "$MINION_HOME/hosts.conf"
    fi
  fi

  # Paths under the old minion home and the old user home, now here.
  local nh; nh=$(phys_dir "$MINION_HOME")
  REWRITE_PAIRS=$(printf '%s\t%s\n' "$(manifest_get "$b" from_home_phys)" "$nh" "$(manifest_get "$b" from_home)" "$nh" \
    "$(manifest_get "$b" from_user_home_phys)" "$HOME" "$(manifest_get "$b" from_user_home)" "$HOME")
  for id in $(task_ids); do
    h=$(meta_get "$id" host)
    if [ -n "$th" ] && [ "$h" = "$th" ]; then
      meta_set "$id" host local          # its worker already runs on this machine
    elif [ "$h" = local ] && [ -n "$fh" ]; then
      meta_set "$id" host "$fh"          # its paths are right there
    elif [ "$h" = local ]; then
      rewrite_meta_paths "$(meta_file "$id")"
      meta_set "$id" moved_from "$from"   # its task folder and worktree stayed there
      task_is_live "$id" && behind="$behind $id"
    fi
  done

  # projects.conf: the new machine as default host becomes local, reusing minion's
  # clone there (~/.minion-host/projects/<name>) when the project had none of its own.
  if [ -n "$th" ] && [ -f "$MINION_HOME/projects.conf" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in '#'*|'') printf '%s\n' "$line"; continue ;; esac
      # shellcheck disable=SC2086
      set -- $line
      if [ "${3:-}" = "$th" ]; then
        name=$1; t=$2; shift 3; rest="$*"
        line="$name $t -${rest:+ $rest}"
        case " $rest " in
          *" clone="*) ;;
          *) [ -d "$HOME/.minion-host/projects/$name/.git" ] && line="$line clone=~/.minion-host/projects/$name" ;;
        esac
      fi
      printf '%s\n' "$line"
    done < "$MINION_HOME/projects.conf" > "$MINION_HOME/projects.conf.tmp" && mv "$MINION_HOME/projects.conf.tmp" "$MINION_HOME/projects.conf"
    awk -v n="$th" '$0 ~ /^#/ || $1 != n' "$MINION_HOME/hosts.conf" > "$MINION_HOME/hosts.conf.tmp" \
      && mv "$MINION_HOME/hosts.conf.tmp" "$MINION_HOME/hosts.conf"
  fi

  # What is left to fix by hand.
  if [ -f "$MINION_HOME/projects.conf" ]; then
    while IFS= read -r line; do
      case "$line" in '#'*|'') continue ;; esac
      name=${line%% *}; ws=$(printf '%s\n' "$line" | awk '{ print ($3 == "" || $3 == "-") ? "local" : $3 }')
      [ "$ws" = local ] || continue
      for tok in $line; do
        case "$tok" in clone=?*)
          clone=${tok#clone=}
          case "$clone" in "~") clone=$HOME ;; "~/"*) clone="$HOME/${clone#\~/}" ;; esac
          [ -d "$clone/.git" ] || fixes="$fixes
  project $name: no checkout at $clone (its clone= setting); clone it there, or edit that line in $MINION_HOME/projects.conf" ;;
        esac
      done
    done < "$MINION_HOME/projects.conf"
  fi
  local ouh; ouh=$(manifest_get "$b" from_user_home)
  if [ -n "$ouh" ] && [ "$ouh" != "$HOME" ] && grep -v '^ *#' "$MINION_HOME/config" 2>/dev/null | grep -qF "$ouh/"; then
    fixes="$fixes
  config: settings still name paths on $from: $(grep -v '^ *#' "$MINION_HOME/config" | grep -F "$ouh/" | sed 's/=.*//' | tr '\n' ' ')"
  fi
  if [ -n "$fh" ]; then
    local lp; lp=$(awk '$0 !~ /^#/ && NF >= 2 && (NF < 3 || $3 == "-") { printf "%s ", $1 }' "$MINION_HOME/projects.conf" 2>/dev/null)
    [ -z "$lp" ] || fixes="$fixes
  projects ${lp% } ran their workers on $fws and now default to this machine; to keep them there, set their host (the third field) to $fh in $MINION_HOME/projects.conf"
  fi
  for id in $behind; do
    fixes="$fixes
  task $id: its worker ran on $from and cannot continue here; close it with minion done $id --discard (its branch stays on the remote)"
  done
  if grep -qs '^ *SLACK_ENABLED=1' "$MINION_HOME/config"; then
    fixes="$fixes
  Slack: stop the bridge on $from before minion up here (minion home move does), and check SLACK_PYTHON can import slack_sdk here (minion doctor)"
  fi

  # The supervisor's conversation: Claude finds it by folder, so put it under this
  # machine's supervisor folder; else the supervisor starts fresh (notes.md moved).
  uuid=$(manifest_get "$b" supervisor_uuid)
  local conv="the supervisor starts a new conversation on minion up (its notes.md moved)"
  if [ -n "$uuid" ] && [ -f "$b/conversation/$uuid.jsonl" ]; then
    dest=$(claude_transcript "$SUP_DIR" "$uuid")
    mkdir -p "$(dirname "$dest")" && { [ -e "$dest" ] || cp "$b/conversation/$uuid.jsonl" "$dest"; } \
      && conv="the supervisor resumes its conversation on minion up"
  fi
  printf '%s\n%s\n' "$from" "$(date '+%Y-%m-%d %H:%M %Z')" > "$STATE_DIR/moved-from"
  rm -rf "$stage"

  echo "imported the minion home from $from into $MINION_HOME"
  [ -n "$bak" ] && echo "the home that was here is kept in $bak"
  [ -n "$th" ] && echo "host $th is this machine now: its projects and tasks are local, and it was removed from hosts.conf"
  [ -n "$fh" ] && echo "the Coder workspace $fws, where this home ran, is host $fh here: its tasks keep running there"
  echo "$conv"
  if [ -n "$fixes" ]; then echo "to fix by hand:$fixes"; fi
  echo "next: minion doctor, then minion up"
}

# Run a shell command line on the machine a home moves to.
home_remote() {  # <command line>
  if [ -n "$HM_WS" ]; then coder ssh "$HM_WS" -- "$1"; else ssh "$HM_SSH" "$1"; fi
}

cmd_home_move() {  # <host> [--dry-run] [--force] [--remote-home <path>] [--minion <command>]
  local dest='' dry=0 force=0 rhome='' mbin=minion th='' t bundle rfile env='' out rc
  local usage="usage: minion home move <host|coder:<workspace>|ssh host> [--dry-run] [--force] [--remote-home <path>] [--minion <command>]"
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) dry=1; shift ;;
      --force) force=1; shift ;;
      --remote-home) rhome=${2:-}; [ -n "$rhome" ] || die "--remote-home needs a path"; shift 2 ;;
      --minion) mbin=${2:-}; [ -n "$mbin" ] || die "--minion needs a command"; shift 2 ;;
      -*) die "$usage" ;;
      *) [ -z "$dest" ] || die "$usage"; dest=$1; shift ;;
    esac
  done
  [ -n "$dest" ] || die "$usage"
  [ -f "$MINION_HOME/config" ] || die "no minion home at $MINION_HOME"
  if t=$(home_moved_to); then die "this home already moved to ${t%%|*} on ${t#*|}; move it from there (or run minion home claim here first)"; fi
  HM_WS='' HM_SSH=''
  case "$dest" in
    local) die "local is this machine" ;;
    coder:?*)
      HM_WS=${dest#coder:}
      th=$(awk -v w="$dest" '$0 !~ /^#/ && $2 == w { print $1; exit }' "$MINION_HOME/hosts.conf" 2>/dev/null) ;;
    *)
      if t=$(conf_lookup "$MINION_HOME/hosts.conf" "$dest"); then HM_WS=${t%% *}; HM_WS=${HM_WS#coder:}; th=$dest
      else HM_SSH=$dest; fi ;;
  esac
  if [ -n "$HM_WS" ]; then need coder; else need ssh; fi
  need tar
  home_check_live "$th" "$force" || exit 1
  [ -n "$rhome" ] && env="MINION_HOME=$(shq "$rhome") "
  rfile=".minion-import-$(date '+%Y%m%d%H%M%S').tgz"
  local how; if [ -n "$HM_WS" ]; then how="coder ssh $HM_WS"; else how="ssh $HM_SSH"; fi
  local import="unset TMUX; f=\$HOME/$rfile; ${env}$mbin home import \"\$f\"${th:+ --this-host $(shq "$th")}$( [ "$force" = 1 ] && echo ' --force'); rc=\$?; rm -f \"\$f\"; exit \$rc"
  if [ "$dry" = 1 ]; then
    echo "dry run; would:"
    echo "  1. check that $mbin runs on $dest (over $how)"
    echo "  2. stop minion here (minion down; workers keep running)"
    echo "  3. bundle this home (minion home export) and copy it to ~/$rfile there"
    echo "  4. import it there: $mbin home import${th:+ --this-host $th}$( [ "$force" = 1 ] && echo ' --force')${rhome:+ (MINION_HOME=$rhome)}"
    echo "  5. mark this home as moved to $dest, so minion up here refuses to start it"
    return 0
  fi
  home_remote "bash -lc $(shq "${env}$mbin help >/dev/null 2>&1")" </dev/null \
    || die "cannot run $mbin on $dest (over $how); install minion there first (see README: Running minion on a remote machine), or pass --minion <path>"
  echo "stopping minion here"
  ( cmd_down ) || true
  bundle=$(mktemp -d "${TMPDIR:-/tmp}/minion-move.XXXXXX") || die "cannot make a temporary folder"
  home_export "$bundle/home.tgz" "$th"
  echo "copying the home to $dest"
  if ! home_remote "umask 077; cat > \"\$HOME/$rfile\"" < "$bundle/home.tgz"; then
    rm -rf "$bundle"
    die "could not copy the home to $dest; nothing changed there. Start minion here again with: minion up"
  fi
  rm -rf "$bundle"
  echo "importing it on $dest"
  out=$(home_remote "bash -lc $(shq "$import")" </dev/null 2>&1) && rc=0 || rc=$?
  printf '%s\n' "$out" | sed 's/^/  | /'
  [ "$rc" = 0 ] || die "the import on $dest failed (above); this home is still active here. Fix that and retry, or start minion here again with: minion up"
  home_mark_moved "$dest"
  echo "moved: this home now runs on $dest, and minion up here refuses to start it (minion home claim undoes that)"
  echo "next, on $dest: minion doctor, then minion up"
  if [ -n "$HM_WS" ]; then echo "from here: coder ssh -t $HM_WS -- minion tui (or minion attach supervisor); web page: coder port-forward $HM_WS --tcp ${WEB_PORT}:${WEB_PORT}"
  else echo "from here: ssh -t $HM_SSH minion tui (or minion attach supervisor); web page: ssh -L ${WEB_PORT}:127.0.0.1:${WEB_PORT} $HM_SSH"; fi
}

cmd_home_claim() {
  local m; m=$(home_moved_to) || { echo "this home is not marked as moved; nothing to do"; return 0; }
  rm -f "$STATE_DIR/moved-to"
  echo "this home is active here again (it was marked as moved to ${m%%|*})"
  echo "make sure minion is stopped there (minion down on ${m%%|*}), so only one machine answers Slack and follows PRs"
}

cmd_home_status() {
  local m
  if m=$(home_moved_to); then
    echo "this home moved to ${m%%|*} on ${m#*|}; minion up here refuses to start it (minion home claim to run it here again)"
  else
    echo "this home is active on this machine ($(uname -n)): $MINION_HOME"
  fi
  [ -s "$STATE_DIR/moved-from" ] && echo "it moved here from $(sed -n 1p "$STATE_DIR/moved-from") on $(sed -n 2p "$STATE_DIR/moved-from")"
  return 0
}

cmd_home() {
  local sub=${1:-status}; shift || true
  case "$sub" in
    status) cmd_home_status ;;
    export) cmd_home_export "$@" ;;
    import) cmd_home_import "$@" ;;
    move) cmd_home_move "$@" ;;
    claim) cmd_home_claim ;;
    *) die "usage: minion home [status] | export [--out <file>] [--force] [--moving-to <where>] | import <file> [--force] [--this-host <name>] | move <host> [--dry-run] [--force] [--remote-home <path>] [--minion <command>] | claim" ;;
  esac
}
