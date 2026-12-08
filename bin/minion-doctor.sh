#!/usr/bin/env bash
# Check that this machine and minion's hosts are ready: same as `minion doctor`.
# Usage: minion-doctor.sh [<host>...]   (default: this machine and every registered host)
self=$0
while [ -L "$self" ]; do
  link=$(readlink "$self"); case "$link" in /*) self=$link ;; *) self="$(dirname "$self")/$link" ;; esac
done
exec "$(cd "$(dirname "$self")" && pwd)/minion" doctor "$@"
