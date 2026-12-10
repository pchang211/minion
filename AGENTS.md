# minion

minion is a supervisor agent plus workers, driven by the `minion` bash CLI. See `README.md` for use and `docs/design.md` for how it works and why.

The minion you are changing may also be running: the user's live instance runs from their own checkout of this repo (usually its `main` branch) with its home in `~/.minion`. Your worktree is a separate copy, but anything you run can still reach the live instance.

## Never touch the live instance

- Do not run `bin/minion` (any copy) without `MINION_HOME` set to a fresh temporary folder: without it, commands act on `~/.minion`, the user's real tasks, supervisor and watcher.
- Never read, edit or delete anything under `~/.minion`, and never kill, attach to or send keys to tmux sessions named `minion-*` or the default tmux server. To try something with tmux, use your own server: `export TMUX_TMPDIR=$(mktemp -d); unset TMUX`.
- Never push to `main` or edit the user's checkout directly.

## Testing

- Run `bash tests/run.sh` in the foreground with a timeout. It runs unit tests, then all end-to-end scenarios in parallel and must end with `all passed`. Each scenario gets a fresh temporary home and its own tmux server. Use `--unit` for just the unit tests, `--list` to see scenario names, or a name or `--filter <regex>` to select scenarios.
- `KEEP=1` keeps each scenario's temporary folder. `SMOKE_TIMING=1` reports check timings, the slowest steps, and both awake and wall-clock time. The per-scenario watchdog fails and kills a step stuck for `SMOKE_STEP_SECS` (default 120).
- Add end-to-end checks to the matching script in `tests/scenarios/` and preserve the original checks listed in `tests/coverage-map.md`.
- For an ad-hoc try, use a throwaway home: `export MINION_HOME=$(mktemp -d)/home TMUX_TMPDIR=$(mktemp -d); unset TMUX; bin/minion init`.

## Code conventions

- Bash that runs on macOS's bash 3.2 as well as Linux bash 5: no associative arrays, `${var,,}`, `mapfile`, or `BASHPID`; BSD and GNU tool differences matter (`sed -i`, `stat`, `date`).
- Scripts sent to hosts (`host_run ... <<'EOF'`, `lib/host-*.sh`, `lib/render.sh`) run on Coder workspaces too: plain shell and standard tools only, nothing from minion's libraries.
- Python (`web/`, `slack/`) uses the standard library only, except `slack_sdk` in the bridge.
- Keep `docs/design.md` in step with behavior changes, and `templates/` (the instructions agents get) in step with what the code expects of them.

## Delivering

When the project's `origin` is the user's local checkout rather than GitHub, there are no PRs: commit on your branch, push it (`git push -u origin <your branch>`, which lands in that checkout as a branch), and report `done:` with the branch name and a short summary. The user reviews and merges it themselves.
