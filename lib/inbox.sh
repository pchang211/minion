# shellcheck shell=bash
# Durable inboxes plus a one-line doorbell typed into the recipient's pane.
# A message is a file inbox/<epoch>-<rand>.msg; moving it to inbox/handled/ is the ack.

msg_name() { printf '%s-%05d.msg' "$(now)" "$RANDOM"; }

# True if someone typed into the supervisor session within SUP_QUIET_SECS.
# client_activity moves only on a person's keys, not on send-keys; no client attached = false.
sup_user_typing() {
  local a t; t=$(now)
  for a in $(tmux list-clients -t "$(tmux_session "$SUP_SESSION")" -F '#{client_activity}' 2>/dev/null); do
    [ $((t - a)) -lt "$SUP_QUIET_SECS" ] && return 0
  done
  return 1
}

# Returns 0 if it rang, 1 if it held off because the user is typing (the watcher rings later).
sup_doorbell() {
  sup_user_typing && return 1
  host_tmux_type local "$SUP_SESSION" "[minion] New messages. Run: minion inbox" >/dev/null 2>&1 || true
}

# Message for the supervisor (always local to MINION_HOME).
sup_post() {  # <text>
  mkdir -p "$SUP_DIR/inbox/handled"
  local f; f="$SUP_DIR/inbox/$(msg_name)"
  printf '%s\n' "$1" > "$f.tmp" && mv "$f.tmp" "$f"
  log "supervisor <- $(printf '%s' "$1" | head -n 1 | cut -c1-160)"
}

sup_unread() { ls "$SUP_DIR/inbox/"*.msg 2>/dev/null | sort; }

# Print and ack every unread supervisor message.
sup_drain() {
  local f n=0
  for f in $(sup_unread); do
    n=$((n + 1))
    printf -- '--- message %s\n' "$(basename "$f" .msg)"
    cat "$f"
    mv "$f" "$SUP_DIR/inbox/handled/"
  done
  [ "$n" -gt 0 ] || echo "(inbox empty)"
  rm -f "$STATE_DIR/sup.rings"
}

worker_inbox_dir() {  # <id>
  printf '%s/inbox' "$(meta_get "$1" task_dir)"
}

worker_doorbell() {  # <id>
  # Headless workers have no prompt to type into; their runner picks messages up itself.
  [ "$(meta_get "$1" mode)" = headless ] && return 0
  local host inbox
  host=$(meta_get "$1" host); inbox=$(worker_inbox_dir "$1")
  host_tmux_type "$host" "minion-$1" "[minion] New instruction waiting. Read each file in $inbox/ oldest first, act on it, then move it to $inbox/handled/." >/dev/null 2>&1
}

# Message for a worker: write on the worker's host, then ring.
worker_post() {  # <id> <text> <steering|watcher>
  local id=$1 host inbox name
  host=$(meta_get "$id" host); inbox=$(worker_inbox_dir "$id")
  name="$(now)-$(new_uuid)-$3.msg"
  printf '%s\n' "$2" | host_write "$host" "$inbox/$name" atomic || die "could not write to $id's inbox on $host"
  meta_set "$id" rings 0
  log "worker $id <- $(printf '%s' "$2" | head -n 1 | cut -c1-160)"
  worker_doorbell "$id" || warn "$id: message saved, but its session is not running (doorbell not delivered)"
}
