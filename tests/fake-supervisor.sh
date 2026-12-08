#!/usr/bin/env bash
# Fake supervisor agent for tests: on every doorbell, drain the inbox into a log.
echo "fake supervisor up"
while IFS= read -r line; do
  case "$line" in
    *'[minion]'*) minion inbox >> "$MINION_HOME/sup-received.log" 2>&1 ;;
  esac
done
