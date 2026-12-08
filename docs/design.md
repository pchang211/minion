# minion: design

minion is a personal software-work assistant. One long-lived **supervisor** agent takes requests from you (terminal or Slack), delegates every code change or investigation to **workers**, watches them, drives their PRs to green, and asks you only for real decisions and merges.

It borrows [firstmate](https://github.com/kunchenguid/firstmate)'s supervision model (one supervisor agent, isolated workers in tmux, durable status and inbox files, remote hosts) and adds a Slack front door, in-house PR babysitting and one-click access to a worker's session.

## Decisions so far

| Topic | Decision | Why / source |
|---|---|---|
| Host | Portable: the same code runs on a laptop or a Coder workspace | Interview |
| Supervisor | One long-lived interactive agent (Claude Code or Codex, configurable) in tmux | Interview; firstmate model |
| Hierarchy | Supervisor + workers only. No second mates | Interview |
| Glue | Bash, like firstmate. Slack is optional; its socket client is the only non-bash piece (Python) | Interview |
| Workers | Claude Code and Codex, behind a small adapter (`lib/agent.sh`) | Interview |
| Remote workers | Coder workspaces (`coder ssh`), plus local | Interview |
| Session access | tmux attach first; web transcript and per-worker Slack threads | Interview: all three, tmux first |
| Task kinds | ship (ends in a PR), research (ends in a report) and review (reviews an existing GitHub PR) | Interview; review, round 5 |
| Validation | In-house babysit: the same worker keeps driving its PR, nudged by the watcher when the PR changes | Interview |
| Merge authority | Only you. `minion merge` requires your recorded words or a Slack button press | Interview |
| Supervisor contract | Short (~1-2 pages); scripts own the mechanics | Interview |
| Restarts | Resume by default: the supervisor and every unfinished worker reopen their earlier conversation; `--fresh` starts over | Interview, round 2 |
| Web view | A small local page (127.0.0.1, token cookie): tasks, each screen and status log, a box to steer | Interview, round 2 |
| Independent review | On demand only: the supervisor spawns a review task when you ask for one. Automatic review of ship PRs comes later | Interview, round 2; round 5 |
| Review skill | A review follows a named skill folder (`SKILL.md`), named by `REVIEW_SKILL` (empty by default: minion names and ships no skill, you provide one) and overridable per project and per spawn, copied into the task folder from your skill folders or the project's base branch, never the PR head; the built-in review is the fallback. The skill decides how to review; minion decides what gets posted | Round 5 |
| Review posting | Findings carry a severity and a confidence. Only high-confidence HIGH/MEDIUM findings are posted without asking, as one COMMENT review with an agent marker; everything else goes to you through the supervisor | Round 5 |
| Review safety | A review worker never runs the PR's code and treats its content as untrusted. Reviews are one-shot: the watcher does not follow a reviewed PR; a re-review is a message you ask for | Round 5 |
| Concurrency | At most `MAX_WORKERS` (5) active workers; spawn exits 75 beyond that | Interview, round 2 |
| Agent and model | Config default, then per-project default, then a per-spawn flag | Interview, round 2 |
| PRs per task | A ship worker may split its task into up to 5 PRs (stacked or independent). The supervisor approves the split, escalating to the user when unsure or the intent is unclear; the user approves each PR's merge; the worker may rebase and force-push only its own stack | Round 4 |
| Worker mode | Headless by default: one non-interactive turn per message (`claude -p`, `codex exec`), with `minion take` to switch to an interactive session on the same conversation | Interview, round 3 |
| Slack | One app (one bot token) for now | Interview, round 2 |
| Memory | Plain `notes.md` | Interview, round 2 |

## Architecture

```
            you (terminal)            you (Slack, optional)
                 │                          │
                 │                 slack/bridge.py (Socket Mode)
                 │                          │ minion send supervisor …
                 ▼                          ▼
        ┌──────────────── supervisor (tmux: minion-supervisor) ────────────────┐
        │ long-lived agent; reads `minion inbox` on each doorbell; acts via     │
        │ the `minion` CLI only                                                  │
        └───────┬──────────────────────────────────────────────┬────────────────┘
                │ minion spawn / send / peek / done             ▲ events
                ▼                                               │
   workers (tmux: minion-<id>, local or on Coder)       minion watch (tmux: minion-watch)
   each in its own git worktree on its own branch       - forwards worker status lines
   reports by appending to <task>/status                - re-rings unread inbox messages
   reads steers from <task>/inbox                       - babysit: polls each PR, nudges its worker
                                                        - flags workers whose pane stopped changing
```

### Files

`install.sh` (repo root) is the optional first-time setup: it checks the tools minion uses (required: `bash`, `tmux`, `git`, `jq` and an agent CLI; warnings for `python3` and `gh`), links `bin/minion` into `~/.local/bin` (or `--bin-dir`) with an absolute link, which `bin/minion` follows to find the repo, and runs `minion init`. It installs nothing, needs no sudo, and never replaces an existing `minion` that isn't its own link, so it is safe to re-run.

`MINION_HOME` (default `~/.minion`) holds everything private:

```
config            shell key=value settings (agents, flags, intervals, Slack switch)
secrets           Slack tokens, mode 600 (optional)
projects.conf     <name> <git url> [default host|-] [base branch|-] [agent=..] [model=..] [clone=..] [review=..]
hosts.conf        <name> coder:<workspace>     ("local" is implicit)
supervisor/       the supervisor's working folder (kept apart from host/, because agents
                  load instruction files from parent folders and local worktrees live in host/)
  AGENTS.md       supervisor contract (CLAUDE.md points at it)
  notes.md        supervisor's durable memory: your preferences, learnings
  inbox/          messages for the supervisor (events, Slack, web, you)
tasks/<id>/meta   key=value task record (host, kind, branch, pr, state, offsets…)
tasks/<id>/status local mirror of the worker's status log
tasks/<id>/brief.md
host/             the "local" host root (same layout as a remote host root)
```

Every host, local or remote, has the same root layout (`$MINION_HOME/host` locally, `~/.minion-host` on Coder):

```
projects/<name>        one clone per project
worktrees/<id>         one worktree per task
tasks/<id>/status      worker's append-only status log
tasks/<id>/inbox/      NNN.msg steering messages; handled/ is the ack
tasks/<id>/brief.md
tasks/<id>/report.md   research or review output
tasks/<id>/report.html a research task's report page: the same report as one self-contained page
tasks/<id>/review-skill/   a review task's copy of its review skill
```

Because the layout is identical, host differences live in one place: `host_run` runs a bash script on the host (locally or through `coder ssh <ws> -- bash -s`).

### Messaging

- **Worker → supervisor.** The worker appends `<epoch> <state>: <message>` to its status file. States: `working`, `paused`, `needs-decision`, `blocked`, `pr`, `ready`, `done`, `failed`. The watcher copies new lines into the local mirror and forwards every non-`working` line to the supervisor inbox. The brief asks for each message to be written for you, in plain English: one or two short sentences, outcome first, what happens next or what is needed from you, without commit hashes, check or job names or file paths unless you need them, and PRs always as full URLs. The machine-read parts stay fixed: the state prefix, the URL after `pr:`/`ready:` and `(part k of n)` (which record the PR), and the worded lines the supervisor acts on (`split plan:`, `review of <url>:`, `draft PR is green`). Minion does not rewrite the lines; they are shown as the worker wrote them.
- **Supervisor/you → worker.** `minion send <id> <text>` writes `inbox/NNN.msg` on the worker's host and types a one-line doorbell into the worker's pane. The worker acts, then moves the file to `inbox/handled/` (the ack). The watcher re-rings an unacked message, then tells the supervisor the worker looks stuck. Sending to a task in `done` whose session is still running (and that was not cleaned up) first appends `working: new message after done` to its status file and sets the task back to `working`, so `minion status` and the web page count it as live while it runs the new turn; its next report sets the state again (a headless turn that ends without one is flagged `paused`).
- **Anyone → supervisor.** Same inbox shape under `supervisor/inbox`. The supervisor runs `minion inbox`, which prints and acks every unread message. The doorbell is typed into the pane you may be typing in, so it would land in your draft and its Enter would send it half-written. Before ringing, minion reads tmux's `#{client_activity}` for every client attached to the supervisor's session (it moves only when a person presses keys, not on `send-keys`); if any typed within `SUP_QUIET_SECS` (15), it holds the ring. A held ring is not recorded in `state/sup.lastring`, so the watcher tries again every round and rings once you have been idle that long; `minion send supervisor` (from the CLI, web page or Slack) leaves its held ring to the watcher the same way. With no client attached it rings at once. Worker doorbells are unchanged.

### Several PRs per task

A ship task is one atomic chunk of work, which may land as a series of PRs: a complex change split into reviewable steps, or separable pieces of one job.

- **Plan.** Before coding more than one PR, the worker reports `needs-decision: split plan: <n> PRs, stacked|independent. (1) … (2) …`. The supervisor approves it when the split clearly serves the user's request, and asks the user when it is unsure, the intent is unclear, the pieces are risky, or the user asked for one PR. At most `MAX_PRS` (5).
- **Branches.** One worktree; PR 1 from `minion/<id>`, PR k from `minion/<id>.k` (ids never contain `.`). Stacked PRs target the branch below; independent ones target the base branch.
- **Recording.** Only `pr:` and `ready:` reports record a PR (`pr: <url> (part k of n)` also records the plan's size), so a PR mentioned in passing is never taken as the task's. `tasks/<id>/prs` lists them; per-PR facts live in the task record under `pr<k>_`. A sixth PR, or a PR from a branch that isn't the task's, is not followed, and both the worker and the supervisor are told. A task created before this keeps its single `pr=` as PR 1.
- **Babysitting** runs per PR (same rules as below), and messages name the PR. When a PR in a stack merges, the worker is told which PR sat on it, to rebase it onto the base branch, `--force-with-lease` push it, and retarget it. The task finishes (`merged`, or `closed`) only when every PR of the plan is merged or closed; until the plan's PRs are all open, the worker is told to open the next.
- **Merging** is one approval per PR: `minion merge <id> --pr <k> --approved "<words>"` (or a Merge button, which carries the PR number). It reads the PR live and refuses one from a foreign branch, one stacked on an unmerged PR, and one that still targets a branch other than the base.
- **Cleanup.** `minion done` checks every `minion/<id>*` branch for unpushed work; `prune` treats the task as finished only when all its PRs are merged or closed and the plan is complete, and cleans up every branch.

### Research report pages

A research task writes its report twice, as one artifact in two formats: `report.md`, which the supervisor reads (`minion report <id>`) and you download, and `report.html`, the same report as one page for you to read in a browser. The definition of done (`templates/dod-research.md`) asks for the same content in both (the same answer, findings, evidence, open questions and recommendation, in the same sections and order), letting only presentation differ, and for the page to be one self-contained file: inline `<style>`, no `<script>`, nothing fetched (diagrams as inline SVG), the answer first, readable in light and dark mode and on a narrow window. It is written by the worker on its host, so it works the same for Claude and Codex and for Coder workers, and nothing leaves the machine.

- **Fetching.** `minion report <id> --html` copies the page into `$MINION_HOME/tasks/<id>/report.html` (through `host_run ... cat`, via a `.tmp` file and `mv`) and prints that path; `--open` then opens it with `open` on macOS or `xdg-open` elsewhere. While the task is live it fetches again on every call, since the worker may rewrite it; a cleaned-up task uses the copy `minion done` made (it caches the page next to `report.md`; a missing page doesn't hold up cleanup). A missing page says `<id> has no report page yet`; the host checks the size first and refuses a page over 5 MB.
- **View and download.** Viewing opens the HTML page; downloading saves the markdown, `report.md`, which every research and review task writes (a review writes no page). So the TUI and the web page offer download for research and review tasks, and view only for research tasks.
- **Saving.** `minion report <id> --save [<path>]` copies `report.md` to `<path>`: a file, or a folder to put `<id>-report.md` in; by default `~/Downloads/<id>-report.md` (the folder is created if missing). With `--html`, `--save` fetches the page as above and saves it instead (`<id>-report.html`). It prints the absolute path it wrote. An existing file is refused unless `--force`, and a missing parent folder is an error rather than created. The copy goes through a temp file next to the target and `mv`, so a failed fetch leaves nothing half-written. With `--open` it opens the saved copy.
- **TUI.** A research task's facts say `Report: v open in your browser · d download (markdown)`, a review's `Report: d download (markdown)`; `v` runs `minion report <id> --html --open` without leaving curses and shows `opened <id>'s report in your browser` or the CLI's error on the footer; `d` runs `minion report <id> --save` the same way and shows `saved <path>` or the error (`<id> has no report yet`; an earlier download is never overwritten, so the footer says the file already exists). On anything but a research task, `v` says `only research tasks have a report page`; on anything but a research task or review, `d` says `only research and review tasks have a report`. The TUI doesn't check for the report ahead of time, which would cost a remote call per task per refresh.
- **Web.** `GET /report/<id>` (signed in, id checked against `ID_RE`) runs `minion report <id> --html` and serves the file, or a 404 with the CLI's error. The page is worker-written HTML (LLM output that may quote repo text), so it is served with `Content-Security-Policy: sandbox; default-src 'none'; style-src 'unsafe-inline'; img-src data:` in place of the page's usual policy (`send()` lets an extra header replace a default of the same name, so there is only one). The sandbox gives it an opaque origin and no scripts, so it can't call `/api/*` with your session cookie to steer workers. The facts of a research task link to it as "View report", in a new tab, and "Download"; a review's facts have "Download report" only. Download is `GET /report/<id>?download=1`, the same route, sign-in and id check, which runs `minion report <id>` and serves `report.md` as `text/markdown` with `Content-Disposition: attachment; filename="<id>-report.md"` (safe to quote, since the id matched `ID_RE`), still under the sandbox CSP; a task with no report yet gets a 404 with the CLI's error. From the TUI it opens as a `file://` page, which has no access to the web page's cookie either.

### Review tasks

`minion spawn <id> --kind review --project <p> --pr <url> [--task <focus>] [--review-skill <name>|none]` starts a worker that reviews an existing GitHub PR (yours, a teammate's, or a minion one). The supervisor spawns one only when you ask.

- **Spawn.** `--pr` is required and must be a full PR URL whose `owner/repo` matches the project's GitHub URL (case-insensitive; a project not on GitHub cannot be used). `--base` is refused: the base comes from `gh pr view` (run locally), which also refuses PRs closed without merging: open and merged PRs can be reviewed (a merged one after the fact; its `refs/pull/<n>/head` stays on GitHub, and the worker takes the change from `gh pr diff`, since the base branch already contains it). The state at spawn is recorded as `review_state`. `--task` is optional (default `Review this PR.`).
- **Worktree.** The host script fetches `refs/pull/<n>/head` (works for forks) into the local branch `minion/<id>`, which is never pushed, and adds the worktree there. The fetched SHA is recorded as `review_head`, with `review_pr=<url>`. Never `pr=`: that key is a ship task's own PR, which status, babysitting and prune would act on.
- **Review skill.** Chosen by `--review-skill`, then the project's `review=`, then `REVIEW_SKILL` (empty by default; a skill you provide); empty or `none` means the built-in review. On the worker's host, spawn looks in `~/.claude/skills/<name>`, then `~/.agents/skills/<name>`, then `.claude/skills/<name>` on `origin/<base>` (never the worktree, which is at the PR head), and copies the folder into `tasks/<id>/review-skill/` (`cp -RL`, so symlinks are followed), so the PR cannot change the instructions that review it and every agent reads one path. A missing skill named by the flag is refused; one named by the project or config warns and falls back to the built-in review (the usual case on a Coder host without your skills). The record keeps `review_skill` and `review_skill_from` (user, project, builtin).
- **Brief.** `templates/dod-review.md`, with its "How to review" part from `review-how-skill.md` or `review-how-builtin.md`. The skill owns how to review; the brief replaces the skill's steps that ask you, post, check out code or start sub-reviewers. Read only: no tests, builds or project commands, only reading, `git` and `gh`.
- **Posting.** Each finding has a severity (HIGH, MEDIUM, LOW, NIT) and a confidence (high only when the worker read the code, can state a concrete failure or a broken written rule, and the line is in the diff). High-confidence HIGH/MEDIUM findings are posted at once as one COMMENT review (`commit_id` = the reviewed head; comments off the diff go into the body; findings someone already raised are skipped; every comment ends with an agent marker naming the `gh` login). Never APPROVE or REQUEST_CHANGES, never one comment at a time.
- **Escalation.** The rest is reported as `needs-decision: review of <url>: posted <k> comment(s) …; <m> finding(s) need the user's call: #…`. The supervisor never decides it: it shows you the findings from `minion report <id>` and sends your choice with your words (`post: 2,5 (user: '…')` or `post: none`), which the worker posts as one more COMMENT review before reporting `done`. With nothing escalated, the worker reports `done:` directly.
- **Re-review.** Only when you ask: `minion send <id> "re-review"` makes the worker fetch the new head, review only the new commits, append to its report and post by the same rules. The watcher never follows a reviewed PR (`record_pr` and babysitting are ship-only).
- **Finishing.** Like a research task: finished when it reported `failed`, or `done` with `report.md`; `minion done` copies the report locally and deletes the local `minion/<id>` branch.

### Babysit

A ship worker opens its PRs as drafts (`gh pr create --draft`) unless the task explicitly asks for a ready-for-review PR. A green draft is reported as `paused:`, not `ready:`; the supervisor asks you whether to mark it ready and, on your word, sends the worker `mark ready: <url>`, which runs `gh pr ready` and goes on babysitting until the PR is `ready:`. When a ship worker reports `pr: <url>`, the watcher records it and polls the PR every `BABYSIT_SECS` with `gh pr view`. It sends the same worker a message only for changes it can act on: a check newly failing, a merge conflict appearing or clearing, new comments or reviews, the review decision or draft flag changing, commits pushed by someone else (a head that isn't the worker's own worktree HEAD), and all checks passing (once per commit). It ignores GitHub reporting mergeability as UNKNOWN, which it does while recomputing after the base branch moves (the last known answer stands), and checks starting, rerunning or clearing without a new failure. An earlier version sent every change of a raw summary; on a real PR that woke the worker about every 2 minutes to say nothing had changed. The message names what changed and the current state, and the worker's brief carries the babysit rules: fix conflicts, classify red checks (stale base, flake, real failure), answer review comments, never merge. When the PR is green, mergeable and approved, the watcher tells the supervisor once per head, and the supervisor asks you. Merged or closed PRs end babysitting.

Keeping the original worker on its PR (instead of starting a fresh agent for each babysit pass) means the fixer has full context of why the code looks the way it does.

### Session access

- `minion attach <id>` opens the worker's tmux session **read-only** (`tmux attach -r`), locally or through `coder ssh -t <ws> -- tmux attach -r -t minion-<id>`, so stray keys never reach a worker. `--write` opens it writable; `minion take` is the normal way to talk to a headless worker. The supervisor always attaches writable. `--print` prints the command, which the supervisor and Slack messages include.
- `minion tail <id>` follows a headless worker's transcript: `transcript.jsonl` in its task folder, read on its host (over `coder ssh` for remote ones). It holds every raw agent event plus minion's own events: each turn with the prompt that started it (the brief, or the messages delivered), and take-over and hand-back. One formatter (`lib/render.sh`) turns Claude's and Codex's event streams into the same small events, rendered as text for the pane and `minion tail`, or as JSON (`--json`) for the web page. Interactive workers and the supervisor have no transcript; `tail` follows their screen instead. The conversation during a take-over is in the agent's own session log, not the transcript.
- `minion peek <id> [lines]` prints the last lines of the pane without attaching.
- The local web page (`minion web --url` prints the sign-in link) lists tasks and shows, for a headless worker, its live transcript as a read-only conversation (streamed with server-sent events from `minion tail --json`, replayed from the start), with its screen on a second tab; for other workers, their screen (last 300 lines). Also each status log, the supervisor's recent messages, and a message box: always open for the supervisor, behind a "Message this worker…" button for workers. It only shells out to the `minion` CLI, so Coder workers look the same as local ones, except that each is marked by where it runs: the server reads `hosts.conf` the way `host_transport` (and the TUI) does and adds `place` and `runs_on` to every task in `/api/tasks`, and the page shows 💻 for a local worker and ☁️ for a Coder one, in the list and in the facts (`runs on 💻 local (this machine)` or `runs on ☁️ <host> (Coder workspace <ws>)`). A second facts line gives the agent and model and where each came from (`agent_text`, the same text as the TUI's), for the supervisor too. The agent's logo (Anthropic's mark for claude, OpenAI's for codex, Google's G for antigravity) sits before its name there and in the list: small inline SVGs drawn in the text colour, so they need no fetch and read in light and dark themes, each titled with the agent's name. Messages sent from it reach the supervisor marked `web:`. A research task's facts link to its report page, and a research task's or review's to its markdown download (see [Research report pages](#research-report-pages)).
- Closing a worker by hand, from either UI, is `minion done <id>`: nothing else changes task state, and what `done` checks (work that hasn't landed) stays the one guard. The web page's worker panel has a "Close worker" button (never on the supervisor; hidden once the task is closed, and cleaned-up tasks leave the list anyway). After a browser `confirm()` it sends `POST /api/close` `{"id": "<id>"}`, which needs the session cookie and a same-origin `Origin` like `/api/send`, refuses the supervisor and anything but an `ID_RE` id and a boolean `discard`, and runs `minion done <id>` (`--discard` only when the body says `"discard": true`). It answers 200 when closed, 409 with `refused: true` and the reason when `done` refused (parsed from `not cleaning up <id>: <reason> (use --discard …)` by `close_result`, the same in `web/server.py` and `tui/tui.py`), and 500 with the CLI's error otherwise. On a refusal the page shows the reason and a separate "Discard and close…" button, which asks for the task id in a `prompt()` and sends `"discard": true` only if it matches. `x` in the TUI is the same flow: a `[y/N]` question on the footer, then, if refused, the reason and a typed confirmation on the bottom lines (Enter submits, Esc cancels; only the exact id discards).
- A Slack thread per worker: replies in the thread steer that worker (outside a DM with the bot, only replies that @mention it).

### Terminal UI

`minion tui` (`tui/tui.py`) is a curses list of the supervisor and tasks with a detail pane, for people who live in the terminal. It is Python standard library only, started by `bin/minion` like the web server, and reads the same data the web page does: `minion status --json` every 3 seconds, the selected task's status file, the supervisor inbox folders, and `hosts.conf`. It never talks to a Coder host itself (no `peek` snapshots), so refreshing stays cheap.

- **Facts.** The detail pane labels one fact per line: where the worker runs (💻 `local (this machine)` or ☁️ `<host> (Coder workspace <ws>)`, from `hosts.conf` read the way `host_transport` reads it), its type (ship, research, review, with what each produces), project, agent and model with where each came from (led by a one-cell stand-in for the agent's logo: ✻ for claude, ֎ for codex, ✦ for antigravity), PRs with their states (a review shows `review_pr`, the PR it reviews; a research task, that `v` opens its report page and `d` downloads its markdown report; a review, that `d` downloads its report), branch, mode and state. Mode says `taken over` only for local headless workers, whose `hl.turn` it can read; finding out for a Coder worker would cost a round trip per refresh. The same emoji marks each task in the list.
- **Emoji and columns.** curses measures ☁️ (☁ plus the emoji selector U+FE0F) as one cell where terminals and tmux draw two, which would shift the rest of the row. So the TUI keeps two blank cells for each icon and writes the emoji straight to the terminal after curses has drawn (cursor addressing from terminfo), then puts the cursor back where curses left it. Without a UTF-8 locale or cursor addressing, or with `MINION_TUI_EMOJI=0`, it draws `L` and `R` instead and leaves out the agent marks (the agent's name already says it). The marks are ordinary one-cell characters, so curses draws them itself.
- **Messages.** `m` on any row opens the user's editor (`$VISUAL`, then `$EDITOR`, then `vi`) on a 0600 temp file, after leaving curses as for less. The file starts with `#` comments naming the recipient and how it's delivered (a worker's next turn, which doesn't interrupt the current one; the supervisor as the user's instruction); those lines are dropped on save. Non-empty text goes to `minion send <id> -` on stdin, so any text survives, and the footer shows the CLI's answer (`sent to <id>`) or its error. An empty message or a non-zero editor exit says `cancelled`. The temp file is deleted either way. The TUI runs the CLI with `MINION_FROM=tui`, so the supervisor sees `tui: ...`, which its contract trusts like `cli:` (it's the user's own terminal).
- **Otherwise read-only.** Apart from `m`, and `x` (closing a worker through `minion done`, asking first; see the web page above for the flow, which is the same), it sends nothing and changes no task state itself (`v` only fetches a research task's report page and opens it, `d` only saves a research task's or review's `report.md`, see [Research report pages](#research-report-pages)); `e` hands the terminal to `minion edit`, which does its own sending. Enter on a worker shows its output read-only: `minion tail <id> --all | less -R +F`, which opens at the end and follows (Ctrl-C stops following, `F` resumes, `q` comes back). Enter on the supervisor runs `minion attach supervisor` (writable, since that's how you talk to it), and `t` runs `minion take <id>`, asking first for a headless worker because taking over pauses its messages. Enter never takes over, so you can't pause a worker by accident. `e` on a headless ship or research task asks, then runs `minion edit <id>` the way `t` runs `minion take`, then waits for Enter (`Press Enter to go back to minion tui.`, in the tmux window too) so the message it sent, or why nothing was, stays readable (and prints nothing extra for Coder: `minion edit` says `Connecting to ☁️ …` itself, first, before it reaches the host); on the supervisor, a review or an interactive worker it shows why not on the footer. A local worker on hold shows `headless (on hold: minion edit)` as its mode.
- **Why less, not a read-only attach.** less needs no tmux and doesn't nest, so it runs in the TUI's own terminal inside tmux or out, and it scrolls and searches the whole transcript rather than one screen. It also avoids attaching read-only clients to the workers' tmux servers (open question 6). An interactive worker has no transcript; `minion tail` gives a snapshot of its screen when its output is a pipe.
- **Stopping the follow.** A follow never ends by itself, and less quitting only reaches `minion tail` as SIGPIPE on its next write. So the tail runs in its own process group with no terminal (Ctrl-C in less doesn't reach it either), and when less exits the TUI signals the whole group (`minion tail`, its `tail -F`, any `coder ssh`): TERM, then KILL after 2 seconds.
- **Connecting.** Before anything that reaches a Coder host, a line says so: `Connecting to ☁️ <host> (Coder workspace <ws>)…`. For the output view it's the first line less shows (less clears the screen as it starts); for a take-over it's printed before the command, or first in the new tmux window. `minion edit` prints it itself before its first remote call (the hold, the wait for the turn and the snapshot all go over `coder ssh`), whether run from the TUI or not. Local workers get nothing extra.
- **Coming back.** For the supervisor and take-overs, outside tmux it leaves curses, runs the command on the terminal, and redraws when you detach; a failure's exit code and last stderr line show on the footer. Inside tmux a nested `tmux attach` is refused, so it runs the command in a new tmux window (`tmux new-window`, every part `shlex.quote`d) and keeps running. That window gets the tmux server's environment, so the command carries `MINION_HOME` and unsets `TMUX` (a local session's `tmux attach` then nests instead of refusing). The window isn't tracked or closed by the TUI.
- **Untrusted text.** Status lines and messages come from workers: control characters (other than tab) are shown as `?` so they can't move the cursor or retitle the terminal. Task ids come only from `status --json` and commands are argument lists.

### Headless workers (default)

Each headless worker still lives in its tmux session (so `attach`, `peek`, the web page and Coder hosts work unchanged), but the session runs `lib/host-runner.sh` instead of an interactive agent:

- **Turns.** The runner runs one non-interactive turn at a time: `claude -p --output-format stream-json` (first turn `--session-id <uuid>`, later turns `--resume <uuid>`), or `codex exec --json` / `codex exec resume <thread id>`. The pane shows a readable live transcript (replies, tool calls, cost per turn); raw events go to `transcript.jsonl` in the task folder.
- **Messages.** A steer or PR update lands in the inbox as before. When the worker is idle, the runner delivers every waiting message as the next turn's prompt and moves them to `handled/` (delivery is the acknowledgement). No doorbell is typed and nothing is re-rung.
- **No silent stops.** If a turn ends while the worker's last report is still `working`, the runner reports `paused: turn ended without a status report` with the worker's last reply. A crashed agent becomes `failed:` with its error; the next message retries.
- **Take-over.** `minion take <id>` asks the runner to switch the pane to an interactive session on the same conversation (`claude --resume`, `codex resume`) once the current turn ends; `--now` stops the turn first. It then attaches. Exiting the agent hands it back; messages that arrived meanwhile run as the next turn. Detaching keeps it interactive until `minion release <id>`, which stops the interactive agent from outside (the runner records its pid in `hl.takepid`) and returns the worker to headless turns; it also cancels a take-over still waiting for the current turn. The conversation is saved as it goes, so only a reply still being written is lost.
- **Edit mode.** `minion edit <id>` (`cmd_edit` in `lib/task.sh`) creates an `editing` marker in the task folder (holding the editing machine's name and minion's pid) and waits for the current turn; `--now` stops it, as for a take-over. While the marker exists the runner starts no turn and keeps `hl.turn` at `editing`. A runner started before this never says `editing`, so if `hl.turn` sits outside `running` for 5 seconds `minion edit` drops the marker and says to restart it. Before and after the user's shell (`host_shell_cmd`: `$SHELL -l` in the worktree, `coder ssh -t` for Coder) it snapshots the worktree's content as a tree: `git add -A` and `git write-tree` with a temporary index (`edit.index`, seeded from the real index so only changed files are hashed, never touching the real one; `.gitignore` is respected) plus `HEAD`. The base is kept in `edit.base`. The diff between the two trees is the user's edit, so whatever the worker left uncommitted before the hold isn't counted, and a commit the user makes is only noted (`HEAD moved`). As soon as the shell exits it prints `Checking <id>'s worktree for changes…` (for Coder, adding that it reads them over `coder ssh`, since the snapshot, the diff and the post all go through it). The same tree and the same `HEAD` as the base means no changes: it prints `No changes; nothing sent to <id>.`, asks for no note, sends nothing and ends the hold. Otherwise it prints `Sending edit changes to <id>…`, the stat's last line, then asks for a one-line note (only on a terminal), prints the exact message between `── Message to <id> ──` and `── End of message ──`, and posts it with `minion send`'s path (so a `done` worker becomes `working`): a fixed paragraph telling the worker to treat the edits as steering, the note, the stat, and the diff, or only the stat and a `git diff <base> <after>` command above 40 KB (unreferenced trees stay in the repository for at least two weeks). The message goes in before the hold ends, so it and any messages that waited run as one turn; then it says `Sent to <id>; …`, or, if the post fails, `not delivered to <id>` (exit 1, the hold still ends, the edits stay in the worktree). An EXIT trap ends the hold on every way out (an error, Ctrl-C while waiting, a closed terminal); Ctrl-C inside the shell belongs to the shell. If the changes can't be read afterwards (the host dropped), the hold stays and `minion edit <id>` on the same machine picks it up once its pid is gone, reusing the saved base; `minion release <id>` removes a leftover hold. Refused: interactive workers, taken-over ones (or a take-over pending), reviews (their worktree is the PR head), workers not running, and a second edit while one is open.
- **Restarts.** If the session dies mid-turn, the restarted runner resumes the conversation with an "interrupted, continue" turn; if it was idle, it just waits for messages.
- What it no longer does: you can't type into a turn that is running (the price of headless). `--mode interactive` (or `WORKER_MODE=interactive`) gives a worker a live TUI as before.

### Restarts and resume

- Claude sessions start with a fixed `--session-id`; `minion` resumes them with `claude --resume <id>`. Codex sessions are resumed with `codex resume --last` run in the same folder (each worker has its own worktree, the supervisor uses `MINION_HOME`).
- Every session start is "resume if there is an earlier conversation, else start fresh", decided on the host itself (`agent_start_cmd`): Claude checks for `~/.claude/projects/*/<id>.jsonl`, Codex for a session log recording that folder.
- `minion up` resumes the supervisor (unless `--fresh`) and restarts every unfinished worker whose session is gone, e.g. after a reboot.
- The watcher restarts a worker whose session ended while its task was unfinished, up to `AUTO_RESUME_MAX` (2) times, telling the supervisor each time; after that it reports it and leaves `minion resume <id>` to the supervisor.
- A resumed agent gets a short prompt: re-read the brief (or `AGENTS.md`), handle leftover inbox messages, continue.

### Finishing and pruning

A worker's last report is a claim, not proof, so `minion prune` decides "finished" from evidence:

| Task | Finished when |
|---|---|
| ship with a PR | GitHub says the PR is merged or closed, read live with `gh`. An open PR keeps the task even if the worker said done; a merged PR finishes it even if the worker never reported. |
| ship without a PR | the worker reported `done` or `failed` |
| research, review | the worker reported `failed`, or `done` with `report.md` written |

A headless worker in the middle of a turn (or taken over, or on hold for `minion edit`) is never finished. On top of that, cleanup runs the same unpushed-work check as `minion done` (uncommitted or untracked files, commits not on the remote), and the dry run shows its verdict, so a wrong "finished" can't lose work.

`minion prune` is a dry run; `--yes` carries it out:

1. cleans up finished tasks that still have a worktree (`minion done`);
2. deletes a cleaned-up ship's local `minion/<id>` branch once its commits are on the remote, or its PR was merged or closed (the commits stay on the PR);
3. with `--remote`, deletes the remote branch once its work landed: the PR was merged, or the branch is contained in `origin/<base>`;
4. deletes the records (here and on the host) of tasks cleaned up at least `PRUNE_DAYS` (14) days ago, except a ship whose local branch is still kept;
5. runs `git worktree prune` in every project clone.

`minion done` now records `outcome` (the last state, or the PR's) and `archived_at` in the task record.

### Existing checkouts

A project's `clone=<path>` makes spawn add worktrees from that checkout on the host instead of minion's own clone in `projects/<name>`. minion never clones into it or creates it (spawn refuses if it's missing); it only fetches `origin` and adds `minion/<id>` worktrees, which still live in minion's `worktrees/` folder. The task records the checkout it used (`clone=` in its record), so cleanup and prune act on the right repo. A path under your local home is stored as `~/...` so it means the same place on a remote host.

### Capacity and agent choice

- A worker holds a slot while its task is `starting`, `working`, `paused`, `needs-decision`, `blocked`, `pr` or `ready`. `minion spawn` exits 75 when `MAX_WORKERS` slots are held; the supervisor tells you which tasks hold them.
- Agent: `--agent` flag, else the project's `agent=`, else `WORKER_AGENT`. Model: `--model` flag, else the project's `model=` (only when the project's agent is the one chosen), else `WORKER_MODEL` (only when `WORKER_AGENT` is the one chosen). The supervisor uses `SUPERVISOR_AGENT`/`SUPERVISOR_MODEL`. Spawn records where each came from in the task's record, `agent_from` (flag, project, config) and `model_from` (flag, project, config, or default when no model applies and the agent picks its own), and the web page and TUI show it: `Agent: claude (from config WORKER_AGENT) · model: opus (from project app)`, or `model: agent default (no model set)`. Tasks spawned before these fields existed show no source. `minion status supervisor` prints the supervisor's `agent=`/`model=` from config, which both UIs show the same way.
- Summary: spawn stores a short description of the task in its record as `summary=`, once, and nothing changes it afterwards (resume, send, restarts and PR updates leave it alone). The supervisor passes it with `--summary` (2-3 plain sentences: what the task is and what done looks like); without the flag, spawn takes the start of the task text, up to 300 characters cut at the last sentence end (or word) that fits. Either way newlines and control characters collapse to spaces and the flag's text is capped at 400 characters, so the record stays one line. No model is called. The web page shows it under the task's name in the list (one dimmed line) and above its facts, as plain text only; the TUI shows it as the first of the task's facts (its list has one line per task, so no room there). `minion status <id>` and `status --json` include it. Tasks spawned before summaries existed have none and show nothing.

### Checking hosts and projects

`minion doctor [<host>...]` checks this machine (the tools minion needs, the supervisor's agent, `coder` when Coder hosts exist) and each host, reached the way spawn reaches it: that it answers and its minion folder is writable; `tmux`, `git`, `jq`, `python3`; each agent that may run there, installed and logged in; that the agents and `gh` are also found inside a tmux session started the way workers are (PATH and `GH_TOKEN` can differ there); and, for each project whose default host it is, the existing checkout or read access to the repo, and push access on GitHub. It exits non-zero only on failures, not warnings. `minion project remove` and `minion host remove` refuse while an unfinished task (or, for a host, a project) uses them.

### Slack (optional)

Enabled with `SLACK_ENABLED=1` and tokens in `secrets`.

- `slack/bridge.py` is the only long-running non-bash piece. It holds the Socket Mode websocket, accepts only the owner, and turns events into `minion` CLI calls:
  - In a DM with the bot every owner message counts. Anywhere else (channels, group DMs, private channels) only a message that @mentions the bot does, so chatting with colleagues in a worker's channel thread never steers it. A mention there arrives as both an `app_mention` and a `message` event; only the `app_mention` is acted on, so it is handled once. The mention is stripped from the text.
  - A message in a worker's thread → `minion send <id> <text>` directly (`sup <text>` goes to the supervisor instead).
  - Any other message → `minion send supervisor "slack <channel>:<thread_ts> <text>"`.
  - Each message acted on gets a 👀 reaction; ignored ones get nothing.
  - The owner's flag reaction (`reaction_added`), `SLACK_FLAG_EMOJI` in config (an emoji name, colons optional; default `warning`, ⚠️, a standard emoji every workspace has and one people rarely add in passing), on one of the bot's messages, in any channel or DM, flags it as unhelpful or misleading: the bridge reads the message (`conversations.replies`, falling back to `conversations.history`), finds its task (the task bound to its thread, or to the message itself when it is a thread root; a cleaned-up task too, as `<id> (closed)`, preferring a live one; `-` if none) and sends `minion send supervisor "flagged: <id|id (closed)|->: <channel>:<ts> the user reacted :<emoji>: (unhelpful or misleading) to: \"<text>\""`, which arrives as `slack: flagged: ...`. Each message is flagged once (`state/slack.flagged` records it), so re-adding the reaction does nothing. Other reactions, other users, reactions on others' messages and `reaction_removed` are ignored, and nothing is posted in Slack. The supervisor discusses the flag with the user in its terminal chat and changes nothing on its own. This needs the `reaction_added` bot event and the `reactions:read` scope, plus the history scopes (`channels:history`, `groups:history`, `im:history`, `mpim:history`) to read the message; `slack/manifest.json` has them, and an app made from an older manifest must add them and be reinstalled.
  - Merge / Hold buttons → `minion merge <id> --approved "slack button by <user>"`.
  - Review requests, the one exception to owner-only: in a channel listed in `SLACK_REVIEW_CHANNELS`, an `app_mention` of the bot by anyone else (not a bot, not in a thread bound to a worker) → `minion send supervisor` tagged `review-request:` instead of `slack:`: `review-request: <channel>:<thread_ts> from <@user>: <text> [thread root: <text>]`. The thread root (fetched with `conversations.replies`, needs `channels:history`/`groups:history`) is added when the mention is a reply, so a PR link posted there is visible. Both texts are flattened to one line and capped at 1000 characters, so they can't pose as a separate inbox message. Entries may be channel ids or names; names are resolved once at start with `conversations.list` (`channels:read`/`groups:read`). Empty means off. Everything else from non-owners (DMs, other channels, plain messages, replies in bound threads, buttons) is still dropped, and the owner's handling is unchanged.
- Outbound posts are plain bash (`curl` to `chat.postMessage`): `minion slack reply`, `minion slack thread <id>`, `minion slack ask-merge <id>`.
- The watcher mirrors forwarded worker status lines into that worker's thread, one post per line, each readable on its own: `*<id>* · <state>: <message> <PR url>`. The link is the task's latest reported PR (or, for a review, the PR it reviews), left off when the line already has a PR URL or the task has none.
- A merged PR is the exception: the watcher's own `merged` event goes to the supervisor only, and minion posts one message of its own instead, whatever merged the PR (the Merge button, `minion merge`, GitHub): `*<id>*: PR #<n> merged (<summary>); <k> more PR(s) still open[, and <j> more PR(s) still to open]. <url>` while PRs of the plan remain, or, when that merge finishes the task, `*<id>* finished: PR #<n> merged (<summary>). Task closed. <url>` (the summary is the task's stored one, cut to 120 characters). That records `slack_final=1`, after which the worker's `done` line goes to the supervisor but not to Slack, as it would only repeat the news. The Merge button's own result (`Merge requested for ...`) stays; a PR closed without merging is mirrored as before.
- Steering looks up a thread's task among live tasks only, so replies in a cleaned-up task's thread go to the supervisor; only the flag lookup also matches cleaned-up tasks.

### Starting agents unattended

- Claude runs with `--permission-mode auto` by default (model-reviewed approvals, as in firstmate), not `--dangerously-skip-permissions`, which shows a one-time warning only you should accept. Codex runs with `--dangerously-bypass-approvals-and-sandbox`. Both are `CLAUDE_FLAGS` / `CODEX_FLAGS` in config.
- Doorbells are typed into panes, so minion starts every agent session with vim keybindings off (`claude --settings '{"editorMode":"normal"}'`, `codex -c tui.vim_mode_default=false`); `AGENT_VIM=1` keeps them. Codex also gets `-c check_for_update_on_startup=false`, since its update prompt waits for a key. Any `-c` makes Codex run without its shared background server (it warns once); sessions are still saved and resumable.
- A worker's brief is passed as standing instructions on every launch and turn (headless turns, take-over, interactive sessions), not only in its first prompt: Claude gets `--append-system-prompt-file <brief>`, Codex `-c developer_instructions=<brief>` (read on the host when the command runs). Agents compact long conversations into a summary, which can drop rules that arrived only in the first prompt; Claude re-renders its system prompt after a compaction, so the brief holds (checked live with a forced compaction). For Codex, the setting applies on every turn; its survival across a Codex compaction is not tested. The supervisor needs none of this: its rules are `AGENTS.md`, which agents reload after compacting.
- Claude and Codex ask "do you trust this folder?" on every new folder, and every worktree is new. With `TRUST_MINION_FOLDERS=1` (default) `lib/host-trust.sh` records trust for the folders minion creates, on that host, before launch: `~/.claude.json` (the worktree and its main clone, as firstmate does) and `~/.codex/config.toml`.

### Where supervisor messages come from

Every supervisor inbox message from a person is tagged with its source: `cli:` (`minion send supervisor` from a terminal), `tui:` (`m` in `minion tui`), `web:` (the web page) or `slack:` (the bridge, owner only). The contract says untagged text is never an instruction. `review-request:` (the bridge, someone else in a review channel) is not an instruction either: the contract allows exactly one action on it, starting a review (`--kind review`, the project whose repo matches, `--pr <url>`, no focus text) when the text or its thread root plainly asks for a review of a linked GitHub PR and no review of that PR is open, then binding the thread and telling the user who asked. Any other instruction in it is ignored, and the review's decisions go to the user, never to the requester. Worker and watcher events start with `[<id>]`.

## Safety boundaries (enforced in scripts, not only prose)

- Workers are always spawned in a fresh worktree on `minion/<id>`; the brief makes them stop if `git rev-parse --show-toplevel` is not that worktree.
- `minion merge` refuses without `--approved "<your words>"`, merges one PR per approval, refuses PRs from branches that aren't the task's and stacked PRs out of order, and logs each approval in the task record.
- `minion done` refuses to delete a worktree with uncommitted changes or commits not on the remote, unless `--discard` is given. `minion prune` goes through the same check, never uses `--discard`, deletes only local branches whose commits are on the remote or a merged or closed PR, and touches remote branches only with `--remote`.
- Inbox and Slack text are data; the supervisor contract says so and the bridge drops non-owner events, except @mentions in `SLACK_REVIEW_CHANNELS`, which arrive under their own `review-request:` tag, one line each, and can at most start a review of a PR in a configured project.

## Verified for real

Beyond `tests/smoke.sh` (fake agents, a stand-in for GitHub), these ran with real agents (a Claude Opus supervisor, Claude Sonnet and Codex workers):

- **Research:** request, spawn, report, the supervisor relaying the findings with the decisions it needed, cleanup.
- **Supervisor oversight:** on a local repo with no GitHub remote, a ship worker committed, pushed and honestly reported `blocked:`; the supervisor read the diff, found committed build artefacts and steered the worker to remove them, never editing the project itself.
- **Ship to a PR:** a real draft PR on a private GitHub repo. The worker followed the repo's PR template and title convention and said an agent opened it; CI went green, the watcher's nudge was acknowledged within seconds, and the supervisor reported green without asking for a merge. (A green draft is now `paused:`, not `ready:`.)
- **Coder host:** a ship worker on a Coder workspace babysat a real PR through CI and review-bot comments.
- **Review:** a review of a real merged PR posted its high-confidence findings, escalated two, and posted those after the user's `post:` reply.
- **Restarts:** the supervisor resumed its conversation after `down`/`up`; a Codex worker killed mid-task was restarted by the watcher on the same conversation and finished.
- **Headless turns and take-over:** Claude and Codex workers carried a question and its answer across turns on one session; `minion take` opened the full history interactively, exiting handed it back, and a message sent meanwhile ran as the next turn. `minion release` handed back workers from outside, and the next headless turn saw what was said during the take-over.
- **Web page:** a message to the supervisor from the page led to the requested action within seconds.

The trials led to: pre-trusting folders, auto permission mode by default, moving the supervisor into `supervisor/` (workers were loading its `CLAUDE.md`), `cli:` tags on command-line messages, and a resume check that no longer matches other folders' sessions.

Not yet exercised for real: a worker fixing a failing check, the Merge button, Slack, and several PRs per task.

## Open questions for the next round

1. Pluggable review harness: on-demand review exists (the `review` task kind, with a pluggable review skill). Still open: reviewing ship PRs automatically, e.g. before `ready`.
2. When all slots are busy, should `minion` keep a real queue that spawns automatically when a slot frees, instead of the supervisor holding requests in `notes.md`?
3. Web page: the transcript view covers headless workers; should interactive workers' conversations (Claude/Codex session logs) be shown too, including what happens during a take-over?
4. Slack: should the supervisor post a short daily digest, or only reply when spoken to and on decisions?
5. Several PRs per task is tested with a stand-in for GitHub only; a live trial on a scratch repo would check stacked PRs, squash merges and retargeting for real.
6. With tmux 3.8, while any read-only client (`minion attach <id>`) is attached to the server, tmux refuses commands from outside clients, `send-keys` included ("client is read-only"), so doorbells to interactive workers and the supervisor fail until it detaches. Headless workers are unaffected (no doorbells). Seen while testing the terminal UI; should attach avoid `-r` (e.g. a read-only view through a linked session) or should sends retry?
