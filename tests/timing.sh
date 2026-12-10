# shellcheck shell=bash
now_ms() {  # awake milliseconds (CLOCK_UPTIME_RAW on macOS; CLOCK_MONOTONIC stops in suspend on Linux)
  perl -MTime::HiRes=clock_gettime -e '$c = eval { Time::HiRes::CLOCK_UPTIME_RAW() } // Time::HiRes::CLOCK_MONOTONIC(); printf "%d\n", clock_gettime($c) * 1000'
}

start_timing() {
  [ -n "${SMOKE_TIMING:-}" ] || return 0
  start_ms=$(now_ms)
  last_ms=$start_ms
  start_wall=$(date +%s)
}

show_timing() {
  printf '%s: %sms awake, %ss on the clock\n' "$1" "$(( $(now_ms) - start_ms ))" "$(( $(date +%s) - start_wall ))"
}
