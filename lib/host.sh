# shellcheck shell=bash
# Host transport. Every host has the same root layout (see docs/design.md);
# only how a script reaches the host differs:
#   local           -> bash -s
#   coder:<ws>      -> coder ssh <ws> -- bash -s

host_known() { [ "$1" = local ] || conf_lookup "$MINION_HOME/hosts.conf" "$1" >/dev/null; }

host_transport() {  # <host> -> "local" | "coder:<ws>"
  [ "$1" = local ] && { echo local; return; }
  local t; t=$(conf_lookup "$MINION_HOME/hosts.conf" "$1") || die "unknown host '$1' (add it to $MINION_HOME/hosts.conf)"
  set -- $t
  case "$1" in coder:?*) echo "$1" ;; *) die "host transport must be coder:<workspace>, got '$1'" ;; esac
}

# Run a bash script (stdin) on a host. Extra args become $1.. in the script; for
# coder they are quoted with rq, since the remote login shell may be zsh.
host_run() {  # <host> [args...] < script
  local host=$1 tr; shift
  tr=$(host_transport "$host")
  case "$tr" in
    local) bash -s -- "$@" ;;
    coder:*)
      local args='' a
      for a in "$@"; do args="$args $(rq "$a")"; done
      coder ssh "${tr#coder:}" -- "bash -s --$args"
      ;;
  esac
}

# Absolute root on the host, cached because remote $HOME needs a round trip.
host_root() {  # <host>
  local host=$1 cache
  [ "$host" = local ] && { echo "$LOCAL_HOST_ROOT"; return; }
  cache="$STATE_DIR/hostroot.$host"
  if [ ! -s "$cache" ]; then
    mkdir -p "$STATE_DIR"
    host_run "$host" <<'EOF' > "$cache.tmp" || { rm -f "$cache.tmp"; die "cannot reach host $host"; }
printf '%s\n' "$HOME/.minion-host"
EOF
    mv "$cache.tmp" "$cache"
  fi
  cat "$cache"
}

# Write stdin to an absolute path on a host.
host_write() {  # <host> <path> [atomic] < content
  local host=$1 path=$2 tr
  tr=$(host_transport "$host")
  if [ "${3:-}" = atomic ]; then
    local cmd='mkdir -p "$(dirname "$1")" || exit 1
tmp=$(mktemp "$1.tmp.XXXXXX") || exit 1
trap "rm -f -- \"\$tmp\"" EXIT
cat > "$tmp" && mv -f "$tmp" "$1"'
    case "$tr" in
      local) bash -c "$cmd" bash "$path" ;;
      coder:*) coder ssh "${tr#coder:}" -- "bash -c $(rq "$cmd") bash $(rq "$path")" ;;
    esac
    return
  fi
  case "$tr" in
    local) mkdir -p "$(dirname "$path")" && cat > "$path" ;;
    coder:*) coder ssh "${tr#coder:}" -- "mkdir -p $(rq "$(dirname "$path")") && cat > $(rq "$path")" ;;
  esac
}

# Command a human runs to open a tmux session on a host. The exact target is
# written -t=<name> (one word): a separate word starting with = is expanded by zsh,
# and these lines are pasted into shells and run unquoted (exec $cmd).
host_attach_cmd() {  # <host> <session> [ro]   ro: read-only (tmux attach -r)
  local tr ro='' t; tr=$(host_transport "$1"); t=$(tmux_session "$2")
  [ "${3:-}" = ro ] && ro='-r '
  case "$tr" in
    local) printf 'tmux attach %s-t%s\n' "$ro" "$t" ;;
    coder:*) printf 'coder ssh -t %s -- tmux attach %s-t%s\n' "${tr#coder:}" "$ro" "$t" ;;
  esac
}

# Command a human runs to end a tmux session on a host.
host_kill_cmd() {  # <host> <session>
  local tr t; tr=$(host_transport "$1"); t=$(tmux_session "$2")
  case "$tr" in
    local) printf 'tmux kill-session -t%s\n' "$t" ;;
    coder:*) printf 'coder ssh %s -- tmux kill-session -t%s\n' "${tr#coder:}" "$t" ;;
  esac
}

# Command line (for bash -c) that opens the user's login shell in a folder on a
# host, with MINION_EDIT=<id> in its environment (`minion edit`).
host_shell_cmd() {  # <host> <dir> <id>
  local tr inner; tr=$(host_transport "$1")
  inner="cd $(shq "$2") && MINION_EDIT=$(shq "$3") exec \"\${SHELL:-bash}\" -l"
  case "$tr" in
    local) printf '%s\n' "$inner" ;;
    coder:*) printf 'coder ssh -t %s -- %s\n' "$(shq "${tr#coder:}")" "$(shq "bash -c $(rq "$inner")")" ;;
  esac
}

# ---- tmux on a host ----
# Each takes a session name and passes the scripts its exact target (tmux_session,
# tmux_pane), so a task never reaches another whose name it is a prefix of.

# Type one line into a pane and press Enter. Text is sent literally.
host_tmux_type() {  # <host> <session> <text>
  host_run "$1" "$(tmux_session "$2")" "$(tmux_pane "$2")" "$3" <<'EOF'
tmux has-session -t "$1" 2>/dev/null || exit 3
tmux send-keys -t "$2" -l "$3"
sleep 0.4
tmux send-keys -t "$2" Enter
EOF
}

host_tmux_alive() {  # <host> <session>
  host_run "$1" "$(tmux_session "$2")" <<'EOF'
tmux has-session -t "$1" 2>/dev/null
EOF
}

host_tmux_capture() {  # <host> <session> <lines>
  host_run "$1" "$(tmux_pane "$2")" "$3" <<'EOF'
tmux capture-pane -p -J -t "$1" -S "-$2" 2>/dev/null
EOF
}
