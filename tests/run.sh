#!/usr/bin/env bash
set -u
DIR=$(cd "$(dirname "$0")" && pwd)
usage() { printf '%s\n' "usage: tests/run.sh [scenario | --filter REGEX | --unit | --list]"; }
case "${1:-}" in
  --help|-h) usage; exit 0 ;;
  --list)
    for file in "$DIR"/scenarios/*.sh; do name=${file##*/}; echo "${name%.sh}"; done
    exit 0 ;;
esac

filter=
unit_only=0
[ "${1:-}" != --unit ] || unit_only=1
case "$#" in
  0|1) ;;
  2) if [ "$1" = --filter ] && [ -n "$2" ]; then filter=$2; else usage >&2; exit 2; fi ;;
  *) usage >&2; exit 2 ;;
esac
scenarios=()
for file in "$DIR"/scenarios/*.sh; do
  name=${file##*/}; name=${name%.sh}
  if [ -n "$filter" ]; then
    printf '%s\n' "$name" | grep -qE -- "$filter" || continue
  elif [ "$#" = 1 ] && [ "$name" != "$1" ]; then
    continue
  fi
  scenarios+=("$name")
done
if [ "$unit_only" = 0 ] && [ "${scenarios[0]:-}" = "" ]; then
  printf 'No matching scenarios. Run tests/run.sh --list to see available names.\n' >&2
  exit 2
fi

. "$DIR/timing.sh"
start_timing
logs=$(mktemp -d /tmp/minion-run.XXXXXX) || exit 1
pids=()
awake=
cleanup() {
  [ -z "$awake" ] || kill "$awake" 2>/dev/null
  rm -rf "$logs"
}
cancel() {
  local pid
  for pid in "${pids[@]:-}"; do [ -z "$pid" ] || kill "$pid" 2>/dev/null; done
  wait
  exit "$1"
}
trap cleanup EXIT
trap 'cancel 130' INT
trap 'cancel 143' TERM
if command -v caffeinate >/dev/null 2>&1; then
  caffeinate -i -w "$$" & awake=$!
fi

unset TMUX
export SMOKE_RUNNER=1
echo "--- unit ---"
if [ -n "${SMOKE_TIMING:-}" ]; then unit_start=$(now_ms); fi
if ! MINION_HOME="$logs/unit-home" bash "$DIR/unit/rules.sh" ||
   ! MINION_HOME="$logs/unit-home" python3 -IB "$DIR/unit/ui.py" ||
   ! python3 -IB "$DIR/unit/review-approval.py"; then
  echo "unit tests failed"
  exit 1
fi
if [ -n "${SMOKE_TIMING:-}" ]; then
  printf 'unit total: %sms awake\n' "$(( $(now_ms) - unit_start ))"
fi
if [ "$unit_only" = 1 ]; then echo "all passed"; exit 0; fi

for name in "${scenarios[@]}"; do
  bash "$DIR/scenarios/$name.sh" > "$logs/$name" 2>&1 &
  pids+=("$!")
done

failed=0
for i in "${!scenarios[@]}"; do
  name=${scenarios[$i]}
  printf '\n--- %s ---\n' "$name"
  if ! wait "${pids[$i]}" || ! grep -qx 'all passed' "$logs/$name"; then
    failed=$((failed + 1))
  fi
  unset 'pids[$i]'
  cat "$logs/$name"
done
[ -z "${SMOKE_TIMING:-}" ] || show_timing "suite total"
if [ "$failed" = 0 ]; then echo "all passed"; exit 0; fi
printf '%s scenario(s) failed\n' "$failed"
exit 1
