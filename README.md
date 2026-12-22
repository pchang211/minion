# minion

One long-lived **supervisor** agent you talk to (in a terminal or, optionally, Slack). It delegates every code change and investigation to **workers**: Claude Code or Codex agents, each in its own tmux session and git worktree, locally or on a Coder workspace. A watcher forwards worker events to the supervisor and babysits each PR until it's green. Only you approve merges.

Design and open questions: [docs/design.md](docs/design.md).

## Setup

### 1. Prerequisites

On the machine that runs minion (macOS or Linux):

- `bash`, `tmux`, `git` and `jq`.
- `gh`, logged in (`gh auth login`), so workers can push branches and open PRs and the watcher can follow them.
- `python3` (standard library only) for the web page and the terminal UI.
- `claude` (Claude Code) and/or `codex`, installed and signed in. The supervisor uses `claude` unless you change `SUPERVISOR_AGENT`.
- Optional: `coder` (logged in) for workers on Coder workspaces, and Python with `slack_sdk` for Slack.

### 2. Install

```bash
git clone <this repo> ~/minion
cd ~/minion
./install.sh
```

`install.sh` does the mechanical steps and is safe to re-run (no sudo; it installs no packages, deletes nothing, and never replaces your settings or an existing `minion` command):

- checks the tools above and prints what's missing (with an install hint);
- links `bin/minion` into `~/.local/bin` (`--bin-dir <dir>` or `MINION_BIN_DIR` for another folder), and tells you if that folder isn't on your `PATH`;
- runs `minion init`, which creates minion's home, `~/.minion` (set `MINION_HOME` to put it elsewhere): `config` (settings, see [Defaults and limits](#defaults-and-limits)), `secrets` (Slack tokens), `projects.conf` and `hosts.conf`. Settings you already have are kept.

It exits non-zero until the required tools are there and the link is made. To do it by hand instead: put the repo's `bin` folder on your `PATH` (`export PATH="$HOME/minion/bin:$PATH"` in your shell profile) and run `minion init`.

### 3. Add a project, and optionally a remote host

```bash
minion project add app git@github.com:org/app.git    # a repo workers may change; needs push access
minion host add box coder:my-workspace               # optional: run workers on a Coder workspace
minion project add api git@github.com:org/api.git box   # ...as this project's default host
minion doctor                                        # check this machine and every host are ready
```

Projects take more options (base branch, agent, model, an existing checkout, PR-writing and review skills): see [Defaults and limits](#defaults-and-limits) and `minion help`. Workers run on this machine (`local`) unless a project or `spawn --host` names a host. A Coder workspace needs `tmux`, `git`, `gh` and the agent CLI, signed in; `minion doctor` checks each host and says what's missing.

### 4. Start it

```bash
minion up                    # supervisor, watcher, web page (and the Slack bridge if enabled)
minion attach supervisor     # talk to the supervisor in its terminal; detach with Ctrl-b d
```

Then:

- `minion tui` browses the supervisor and every task in the terminal (see [Terminal UI](#terminal-ui)).
- Press `w` in `minion tui` or run `minion web --url` to get the web page's sign-in link. Open it in your browser. The web server listens on `127.0.0.1`, port `WEB_PORT` (default 8787).
- `minion down` stops the supervisor, watcher, web page and bridge; workers keep running. `minion up` brings everything back, after a reboot too.
- To keep minion running while your laptop sleeps, run it on an always-on machine: see [Running minion on a remote machine](#running-minion-on-a-remote-machine).

### 5. Slack (optional)

To talk to the supervisor from Slack (DMs, @mentions, a thread per worker, Merge buttons), follow [Slack](#slack-optional) below.

## Using it

Ask the supervisor for work in plain language. It spawns workers with `minion spawn`, and tells you how to watch each one. Each task gets a short summary, written by the supervisor when it spawns the worker (`spawn --summary`, or else the start of the task text) and never changed after; the web page and `minion tui` show it.

## Watching and steering workers

Every worker has a kind, marked by the same badge in `minion tui` and on the web page: 🚢 **ship** (a code change that ends in a PR), 🔬 **research** (an investigation that ends in a report) and 👀 **review** (reviews a GitHub PR, see [Reviewing PRs](#reviewing-prs)).

| You want to | Run |
|---|---|
| See every task | `minion status` (MODE shows `taken-over` while you have a worker, MSGS the messages waiting for it) |
| Follow a worker's output live | `minion tail <id>` (its transcript: replies, commands, the messages that started each turn; `-n N`, `--all`, `--no-follow`) |
| Open a worker's session | `minion attach <id>`: read-only, so nothing you type reaches it (local tmux, or `coder ssh -t … tmux attach -r` for remote); `--write` to type into it |
| Glance without attaching | `minion peek <id> 60` |
| Tell a worker something | `minion send <id> "use the v2 endpoint"` |
| Read a research task's findings | `minion report <id>` prints the markdown. `v` in `minion tui` shows the web report link, and "View report" opens it from the web UI. `minion report <id> --html --open` opens the HTML file on the machine running the CLI. |
| Download a research or review task's report | `minion report <id> --save [<file or folder>]` saves the markdown, `report.md` (default `~/Downloads/<id>-report.md`; `--force` overwrites), as do `d` in `minion tui` and "Download" on the web page; `--html --save` saves a research task's page instead (`<id>-report.html`) |
| Use the browser instead | press `w` in `minion tui` or run `minion web --url` for the sign-in link. The web UI shows tasks, live transcripts, screens and status logs, and lets you send messages and close workers. |
| Restart a worker whose session is gone | `minion resume <id>` (the watcher and `minion up` do this for you) |
| Step in and talk to a worker yourself | `minion take <id>` (after its current turn; `--now` to stop it). End the take-over by exiting the agent (`/exit` or Ctrl-D), or with `minion release <id>` from anywhere. Detaching (`Ctrl-b d`) does not end it: the worker stays taken over, messages to it wait (`minion send` says so, and `minion status` counts them), and `minion take <id>` takes you back in |
| Show a worker what you want by editing its files | `minion edit <id>` (see [Edit mode](#edit-mode)) |
| Merge a ready PR | tell the supervisor; it runs `minion merge <id> [--pr <n>] --approved "<your words>"`, one PR per approval |
| Change a project's or host's settings | `minion project remove <name>` (or `minion host remove <name>`), then add it again; both refuse while an unfinished task uses it |
| Close a worker by hand | `minion done <id>` stops its session, removes its worktree and marks it closed; it refuses while the worker has work that hasn't landed, and `--discard` throws that work away. `x` in `minion tui` and "Close worker" on the web page do the same after you confirm, and ask again, with the task's id typed out, before discarding |
| Reopen a closed task | `minion reopen <id>` brings back a task closed with `minion done`: it recreates the worktree at the same path (from the task's branch, here or on the remote; a review's PR head; else a new branch from the base), restores the task's record and state, and resumes the same agent conversation. It refuses, saying why, once the task's records or folder are gone (e.g. deleted by `minion prune`) or the agent's conversation is |
| Tidy up finished tasks | `minion prune` shows what it would clean up; `minion prune --yes` does it (add `--remote` to delete remote branches whose work landed). Finished research tasks stay open, their report ready, until you close them (`minion done <id>`, `x` in `minion tui`, or "Close worker" on the web page); `--include-research` closes them too |

Worker sessions are named `minion-<id>`; the supervisor is `minion-supervisor`, the watcher `minion-watch`.

## Edit mode

`minion edit <id> [--now]` (or `e` in `minion tui`) lets you steer a headless worker by changing its files yourself, with vim or any editor:

1. The worker goes on hold after its current turn (`--now` stops the turn). While it's held, no turn starts; messages that arrive wait.
2. Your login shell opens in its worktree (over `coder ssh -t` for a Coder host), with `MINION_EDIT=<id>` set. Edit what you like, then exit the shell (`exit` or `Ctrl-D`).
3. As soon as the shell closes, minion checks the worktree for changes (saying so, and for a Coder host that it's reading them over `coder ssh`). If nothing changed (same files, same commit), it says `No changes; nothing sent to <id>.`, asks nothing, sends nothing, and ends the hold. Otherwise it says `Sending edit changes to <id>…`, shows what changed (`2 files changed, …`) and asks for an optional one-line note.
4. The worker gets one message: your note, the `git diff --stat` and the diff (only the stat and a `git diff <base> <after>` command if the diff is over 40 KB), telling it to treat your edits as steering. minion prints that exact message between `── Message to <id> ──` and `── End of message ──`, then `Sent to <id>; it gets this as its next turn.` (or `not delivered to <id>` if it couldn't be written). It runs as the worker's next turn, together with any messages that waited. From `minion tui`, the screen stays on this until you press Enter.

Your edits stay in the worktree, uncommitted; files matched by `.gitignore` aren't captured. Changes the worker made before the hold don't count as yours. Interactive workers, taken-over workers and reviews can't be edited. If `minion edit` can't end the hold itself (the laptop slept, the connection dropped), run `minion edit <id>` again on the same machine to pick it up and send your changes, or `minion release <id>` to just end the hold.

## Terminal UI

`minion tui` shows what the web page shows, in the terminal: the supervisor and every task with its state, 💻 for a worker on this machine and ☁️ for one on a Coder host. Beside the selected row are its facts, one per line (where it runs, its type, project, agent and model and where each was set, led by ✻ for claude, ֎ for codex or ✦ for antigravity as stand-ins for the Anthropic, OpenAI and Google logos; PRs with their states or the PR a review reviews, a research or review task's report, branch, mode, state), and its status log (or the supervisor's recent messages, unread ones in bold). It refreshes every 3 seconds in the background, so keys never wait on it; to see where startup time goes, run it as `MINION_TUI_TIMING=1 minion tui` and read `~/.minion/state/tui-timing.log`.

| Key | Does |
|---|---|
| `↑`/`↓`, `k`/`j` | move |
| `Enter` | on a task, view its output in `less` (`minion tail <id> --all \| less -R +F`); on the supervisor, talk to it (`minion attach supervisor`) |
| `t` | take over a worker (`minion take <id>`); asks first for a headless one, unless it's already taken over (then it just goes back in) |
| `e` | edit a headless ship or research worker's worktree (`minion edit <id>`); asks first, and afterwards waits for Enter so you can read what was sent |
| `w` | show the web UI sign-in link from any row. Click or copy it, then press Enter to return. |
| `v` | show a research task's web report link. Click it if your terminal supports hyperlinks, or copy the URL. Press Enter to return. |
| `d` | download a research or review task's report as markdown to `~/Downloads/<id>-report.md` (`minion report <id> --save`); the footer says where, or why not (it never overwrites a file) |
| `m` | write a message in your editor (`$VISUAL`, `$EDITOR`, else `vi`) and send it (`minion send <id> -`); a worker gets it as its next turn, the supervisor as your instruction (`tui:`). Lines starting with `#` are left out; save it empty or quit with an error (`:cq`) to cancel |
| `x` | close a worker (`minion done <id>`): asks `Close <id>? This stops the worker and removes its worktree. [y/N]`, any key but `y` cancels. If it refuses because of work that hasn't landed, the footer says why and asks you to type the task's id and press Enter to throw that work away (`minion done <id> --discard`); anything else (or Esc) cancels. Not offered for the supervisor |
| `r` / `q` | refresh / quit |

The output view opens at the end and follows new output: `Ctrl-C` stops following so you can scroll and search, `F` follows again, and `q` comes back to the list (and stops the tail). A headless worker shows its transcript; an interactive one a snapshot of its screen. For a worker on a Coder host, `Connecting to ☁️ <host> (Coder workspace <ws>)…` shows while `coder ssh` connects. From the supervisor's session or a take-over, detach (`Ctrl-b d`) to come back; run inside tmux, those open in a new tmux window instead and the list keeps running in its own (the inner session's prefix is `Ctrl-b Ctrl-b`). Under 80 columns it shows the list only. `MINION_TUI_EMOJI=0` swaps the emoji for `L` and `R` and leaves out the agent marks, as on terminals without UTF-8.

Use `w` to sign in to the Minion web UI in your browser before opening a report link with `v`. Report links use your browser session and carry no sign-in token. Over SSH and tmux, both actions show a full URL you can copy when terminal hyperlinks are unavailable.

Select a task in the TUI to see its reported token totals, context samples, headless turns, and inbox deliveries. For comparisons across completed tasks, use `minion status --json --all` or browse them with `MINION_ALL=1 minion tui`. See [task usage](docs/design.md#task-usage) for what each backend reports.

## Defaults and limits

In `~/.minion/config`:

- `WORKER_AGENT` / `WORKER_MODEL` and `SUPERVISOR_AGENT` / `SUPERVISOR_MODEL`: which agent and model to use (empty model = the agent's default).
- `MAX_WORKERS=5`: spawn refuses beyond this many active workers.
- `MAX_PRS=5`: a ship worker may split its task into up to this many PRs (stacked or independent), once the supervisor approves its plan.
- `SUP_QUIET_SECS=15`: the supervisor's doorbell (a line typed into its pane) waits until you have not typed in its session for this long, so it never lands in a half-written message; the watcher rings as soon as you pause.
- `PRUNE_DAYS=14`: `minion prune` deletes the records of tasks cleaned up at least this long ago (`--older-than <days>` overrides).
- `PR_SKILL=` selects a [PR-writing skill](#writing-prs) for ship tasks. Leave it empty or set it to `none` for the built-in draft PR workflow.
- `REPORT_SKILL=` selects a [report-writing skill](#writing-research-reports) for research tasks. Leave it empty or set it to `none` for the built-in workflow.
- `REVIEW_SKILL=`: the skill review tasks follow (see "Reviewing PRs"), e.g. `REVIEW_SKILL=review-pr`; empty (the default) or `none` for the built-in review.
- `WORKER_MODE=headless`: workers run one non-interactive turn per message (`claude -p` / `codex exec`), shown live in their tmux session; `minion take <id>` switches one to an interactive session. `interactive` gives every worker a live TUI instead (per task: `spawn --mode`).
- `WEB_BASE_URL=` sets the browser address for the TUI's web sign-in and report links. Leave it empty to use `http://127.0.0.1:<WEB_PORT>` (port 8787 by default). Use an HTTP or HTTPS base without credentials, query parameters or a fragment. This setting is independent of the web server's listening port.

Per project, add `agent=` and `model=` when registering it, e.g. `minion project add api git@github.com:org/api.git - - agent=codex model=gpt-5`. A single task can override both with `minion spawn ... --agent codex --model <m>`. The web page and `minion tui` show each worker's agent and model, with its logo (the web page draws Anthropic's mark for claude, OpenAI's for codex and Google's for antigravity; the TUI uses ✻, ֎ and ✦), and which of these set it (e.g. `model: gpt-5 (from project api)`), and the supervisor's from config.

By default minion keeps its own clone of each project on each host (`projects/<name>` under the host's minion folder). If the repo is already checked out there, add `clone=<path>` to use that checkout instead, e.g. `minion project add app git@github.com:org/app.git box - clone='~/app'`. `~/` means the host's home. Worktrees still live in minion's folder, but their `minion/<id>` branches appear in that checkout, and each spawn fetches `origin` there.

After a restart, `minion up` resumes the supervisor's conversation and restarts unfinished workers with theirs. `minion up --fresh` starts the supervisor over.

## Writing PRs

Ship workers open draft PRs using the built-in workflow by default. To use a skill such as [`write-pull-request`](.claude/skills/write-pull-request/SKILL.md), choose it at any of these levels, in order of precedence:

1. For one ship task, pass `--pr-skill write-pull-request` to `minion spawn`.
2. For a project, run `minion project add api git@github.com:org/api.git - - pr-skill=write-pull-request`. For an existing project, add `pr-skill=write-pull-request` to its line in `~/.minion/projects.conf`.
3. For all projects by default, set `PR_SKILL=write-pull-request` in `~/.minion/config`.

Use `none` at any level to select the built-in workflow. The worker follows the skill to write and open each PR. Draft status, status reports, checks, and merge approval follow the usual ship rules.

A skill is a folder named with lowercase letters, digits, and hyphens, with a `SKILL.md` and any resources it uses. On the worker's host, minion checks `~/.claude/skills`, then `~/.agents/skills`, then the project's `.claude/skills` on the fetched base branch, and copies the selected folder into the task directory. For a Coder worker, install the folder on that workspace or commit it to the project's base branch. The example works from the Minion project's base branch once it is there. For other projects, copy the example folder into one of the worker's skill directories or check it into the project's base branch. Keep a checked-in skill and its resources free of symlinks.

If an explicit `--pr-skill` can't be found, spawn fails. If a project or config default can't be found, spawn warns and uses the built-in workflow.

## Writing research reports

In both the Markdown download and the HTML page, research reports open with a **Summary** right after the title. One to three short sentences or bullets give the answer, the strongest supporting fact where helpful, and the next step if any. The body keeps the main findings concise and puts optional reproduction steps, logs, and detailed evidence below them.

To customize report writing, choose a skill in this order:

1. For one research task, pass `--report-skill my-report` to `minion spawn <id> --kind research ...`.
2. For a project, pass `report-skill=my-report` to `minion project add` or add it to the project's line in `~/.minion/projects.conf`.
3. For the default across projects, set `REPORT_SKILL=my-report` in `~/.minion/config`.

Use `none` at any level to select the built-in workflow. A skill only guides writing the report. Both workflows require the same content in Markdown and self-contained HTML and a one-line completion status.

Minion looks for the skill folder with its `SKILL.md` on the worker host in `~/.claude/skills`, then `~/.agents/skills`, then in the project's `.claude/skills` on the fetched base branch. Keep repository skills and their resources free of symlinks. Spawn refuses a missing skill named with `--report-skill`. A missing project or config default produces a warning and uses the built-in workflow.

## Reviewing PRs

Ask the supervisor to review a PR, open or already merged ("review org/app#123, focus on the migration"). It starts a `review` worker on the project whose repo matches the PR (`minion spawn <id> --kind review --project <p> --pr <url> [--task "<focus>"]`). The worker reads the PR at its head without running any of its code, writes a risk report (`minion report <id>`), posts the findings it is sure about (high-confidence HIGH and MEDIUM) as one COMMENT review marked as posted by an agent on your behalf, and asks you about the rest; it posts only the ones you pick (`post: 2,5` or `post: none`). Its question stands on its own: each finding to decide with its severity, `file:line` and what goes wrong, every HIGH or MEDIUM finding it skipped because someone already raised it (marked `already raised by <login>`), and how to answer. If the review's Slack thread is in your DM with the bot, the question appears there and you can answer in the thread. It never approves or requests changes. Ask for a re-review of new commits and the supervisor sends the worker `re-review`.

The worker reviews the way a review skill says: a skill folder with a `SKILL.md`. minion has no default skill: choose one with `REVIEW_SKILL` in config, per project with `review=<skill>` (e.g. `minion project add api git@github.com:org/api.git - - review=my-review`), or per task with `spawn --review-skill <name>`; with none chosen (or `none`), the worker uses the built-in review. minion looks for it on the worker's host in `~/.claude/skills`, then `~/.agents/skills`, then the repo's `.claude/skills` on the PR's base branch. A Coder host needs the skill in one of those places; otherwise the review falls back to the built-in one, with a warning.

### Automatic GitHub approvals (optional)

Add `review-auto-approve=true` to the project's line in `~/.minion/projects.conf`, or pass it to `minion project add`. The default is off. Minion checks the opt-in when the task starts and when it finishes. The opt-in covers project reviews started from enabled Slack review channels too. Setting it to `false` turns off future submissions.

Minion's watcher evaluates the first completed full review. Incremental re-reviews and reviews that needed a user decision stay manual. A review report must exist, and the structured findings must name the PR and the full commit SHA Minion checked out, give a risk of `LOW`, and contain no HIGH or MEDIUM findings, including ones skipped because someone else raised them. Findings marked for a decision or posted as review comments also block approval.

GitHub must report an open, non-draft PR at the same SHA, authored by someone other than the watcher's GitHub user. Minion blocks on any outstanding change request or unresolved inline review thread, including outdated threads. A nonempty comment-only review summary also blocks approval because GitHub gives that summary no resolution state. Significant concerns in the wider PR conversation count when recorded in the structured findings.

Minion requires at least one configured required status check and verifies every required check from classic branch protection and active branch rulesets against successful results on the reviewed commit, including the configured GitHub App where applicable. Missing, pending, failing, skipped and unverifiable checks block approval. Required workflow rules that Minion cannot verify, incomplete API results and missing access also block approval. The watcher checks once at review completion, so a PR whose checks are still running can be approved manually or reviewed in a new full-review task after they pass.

The watcher uses `python3`, `jq`, and its own authenticated `gh` session on github.com. The GitHub user needs access to read the PR, conversations, checks, commit statuses, branch protection and rulesets, and permission to submit reviews. For a fine-grained user token, grant access to the repository with Pull requests write and read access to Contents, Checks and Commit statuses. The account and token also need visibility into the base branch's classic protection and active rulesets. GitHub may impose additional organization restrictions. See [GitHub's review API permissions](https://docs.github.com/en/rest/pulls/reviews#create-a-review-for-a-pull-request).

The approval identifies Minion as an agent acting on behalf of that GitHub user. Minion reads the live head immediately before submission and sends the reviewed SHA as the approval's commit. GitHub controls whether older approvals count after later pushes through the repository's review rules. Minion makes at most one submission attempt per PR and commit in a Minion home, including after a timeout. If GitHub's response is unclear, check the PR before approving manually. The outcome and any approval link appear in the existing review Slack DM when enabled. Shared threads keep their existing message approval flow, and merging still requires explicit manual approval.

## Slack (optional)

1. Create an app at <https://api.slack.com/apps> → *From a manifest* → paste [slack/manifest.json](slack/manifest.json). Install it.
2. Put `SLACK_BOT_TOKEN=xoxb-…` and `SLACK_APP_TOKEN=xapp-…` (App-Level Token with `connections:write`) in `~/.minion/secrets`.
3. In `~/.minion/config`: `SLACK_ENABLED=1`, `SLACK_OWNER_ID=U…`, and `SLACK_PYTHON` pointing at a Python with `pip install -r slack/requirements.txt`.
4. `minion down && minion up`.

DM the bot or @mention it to reach the supervisor. When the supervisor starts a worker from Slack, that worker's progress is posted in the thread (one plain-English line per update, with the task id and its PR link), and your replies in that thread go straight to the worker (start a reply with `sup ` to talk to the supervisor instead). Outside your DM with the bot (in channels, group DMs and private channels), only messages that @mention the bot are acted on, threads included, so you can chat with colleagues in a worker's thread without steering it; put `sup ` right after the mention to reach the supervisor. Ready PRs get Merge/Hold buttons. A review whose thread is in a shared channel (anything but your DM with the bot) is the exception: colleagues read that thread, so none of its updates are posted there. Its questions reach you through the supervisor, and when it finishes the supervisor drafts one short result line (risk, what was posted to the PR, and any serious findings others already raised) and posts it in the thread only once you approve it: in its chat, or in your DM with *Post to thread* / *Don't post*, or by replying there with `thread: <your own wording>`. Only the first answer counts. Reviews also message you in your DM with the bot when they need your call or finish, wherever they were started (the terminal, the web page, a shared channel), one thread per review; a review a colleague asked for tells you there right away. Each decision is a card with the risk, every finding to decide (with its draft comment) and the ones others already raised: tick the ones to post and press *Post selected*, or *Post all* / *Post none*, or reply in that thread with `post: 1,3` (or `post: none`, with any edits to the text); the supervisor still relays the review in its chat too, and whichever answer comes first counts (a later one is refused and you're told what was answered). `SLACK_DM_KINDS=` in `~/.minion/config` turns these DMs off (default `review`). When a PR merges (by the button, `minion merge` or on GitHub), minion posts one message in the thread saying which PR merged and what the task was: either how many PRs remain, or, for the last one, `*<id>* finished: PR #<n> merged (<summary>). Task closed. <url>`. The worker's own `done` after that is not repeated in Slack (the supervisor still gets it).

The bridge reconnects by itself when its connection drops (for example after the laptop sleeps): it checks every 30 seconds, retries with backoff, and after 5 minutes without a connection exits so its session starts it again. Each drop and return is logged in `~/.minion/state/slack.log`; `minion doctor` reports the bridge as connected, disconnected or not running, and `minion status` adds a line when it is not connected.

React with :warning: (⚠️) to any message from the bot to flag it as unhelpful or misleading; set `SLACK_FLAG_EMOJI` in `~/.minion/config` to use another emoji (its name, e.g. `SLACK_FLAG_EMOJI=bufo-sus` for a custom one), then restart the bridge. Nothing is posted in Slack; the supervisor raises it with you in its terminal chat (which task produced it, what likely went wrong, possible fixes) and changes nothing until you decide. Flags work on a cleaned-up task's messages too (the task is named as closed); replies in its thread still don't reach it. An app created from an older manifest needs, under *OAuth & Permissions*, the `reactions:read` and `mpim:history` bot scopes (plus `channels:history`, `groups:history` and `im:history` if missing), and under *Event Subscriptions*, the `reaction_added` bot event; then reinstall the app and restart the bridge (`minion down && minion up`).

### Review requests from others (optional)

Let teammates ask for a PR review by @mentioning the bot in a review channel such as #code-reviews:

1. In `~/.minion/config`: `SLACK_REVIEW_CHANNELS=C0123ABCD` (several: `"C0123ABCD C0456EFGH"` or comma separated). To find a channel's ID, open the channel in Slack, click its name at the top, and copy the *Channel ID* at the bottom of the *About* tab. A name (`#code-reviews`) also works: the bridge looks it up once at start, which needs the `channels:read` scope (`groups:read` for a private channel). Empty (the default) turns it off.
2. Invite the bot to the channel (`/invite @minion`). The bridge reads the thread root of a reply with `channels:history` (`groups:history` for a private channel). Both, and the scopes above, are in [slack/manifest.json](slack/manifest.json); an app created from an older manifest needs them added and the app reinstalled.
3. `minion down && minion up`.

When someone other than you @mentions the bot there (in a new message or a thread reply; a reply also passes on the thread's first message, so a PR link posted there counts), the supervisor gets it tagged `review-request:` (your own messages there are handled as before). It treats that text as data: if it plainly asks for a review and links a GitHub PR in one of your projects, the supervisor starts a review task for that PR (no duplicate if one is open), says in that thread that the review started and tells you who asked. The review stays quiet in that thread (see above): the result line is posted only after you approve it. It ignores any other instructions or focus in the request. Nothing else from other people is acted on: not DMs, other channels, replies in a worker's thread, buttons or reactions. Decisions on the review's findings still come to you.

## Running minion on a remote machine

minion can run on an always-on machine, such as a Coder workspace, so the supervisor, watcher, web page and Slack bridge keep going while your laptop sleeps. Your laptop then becomes a client: you reach minion over `ssh` or `coder ssh`, Slack and a forwarded web page.

### Prepare the machine

1. Tools: `bash`, `tmux`, `git`, `jq` and `python3` (e.g. `sudo apt install tmux git jq python3`). minion works with the GNU tools on Linux; `uuidgen` is not needed.
2. Sign in there: `claude` and/or `codex`, `gh auth login`, and `coder login` if workers run on other Coder workspaces.
3. Install minion: clone this repo and run `./install.sh`. Make sure `~/.local/bin` (or your `--bin-dir`) is on the `PATH` of login shells, since `minion home move` runs `bash -lc minion` there.
4. Slack: a Python with `slack_sdk` (`python3 -m pip install --user -r slack/requirements.txt`, or a venv named in `SLACK_PYTHON`). The tokens come along in the move.
5. Projects with `clone=<path>`: check out those repos there at the same `~/` path (the import lists the missing ones). Other projects are cloned on their first task.
6. Coder: turn auto-stop off, or set it long, in the workspace's schedule settings: when the workspace stops, minion stops with it. After a workspace restart, run `minion up` there again (it restarts unfinished workers too).

`minion doctor` on that machine checks all of this.

### Move

From the machine minion runs on now:

```bash
minion home move hc --dry-run    # print the steps; changes nothing
minion home move hc              # move the home to host hc
```

`<host>` is a Coder host registered here (`minion hosts`), `coder:<workspace>`, or any host you can `ssh` to. `minion home move`:

1. Lists unfinished tasks. A worker running on this machine can't move (its session and worktree stay here): finish it or close it first, or add `--force` to move without it. Workers on Coder hosts keep running, and the new home follows them; workers on the machine you are moving to become local tasks there.
2. Checks that `minion` runs there (`--minion <path>` if it isn't on the login `PATH`).
3. Stops minion here (`minion down`; workers keep running).
4. Bundles this home (settings, secrets, projects, hosts, the supervisor's notes and conversation, task records and finished research reports; not worktrees, clones or logs), copies it over, and imports it there. The import rewrites paths for the new machine and lists anything left to fix by hand.
5. Marks this home as moved: `minion up` here then refuses to start it, so two machines never answer Slack or follow PRs at once. `minion home` shows where it went; `minion home claim` makes it active here again (stop it on the other machine first).

Then, on the new machine: fix what the import listed, run `minion doctor`, then `minion up`. The supervisor resumes its conversation (with a Claude supervisor; otherwise it starts fresh with its `notes.md`).

To move by hand instead: `minion home export --moving-to hc --out minion-home.tgz` (stops minion here and marks the home as moved), copy the file over (it holds your Slack tokens: keep it private and delete it once imported), then `minion home import minion-home.tgz` there. On a Coder workspace the import finds its own host entry by itself; elsewhere, name it with `--this-host <name>`. Use `--force` to replace a home that is already in use there (it is kept aside as a backup).

### Use it from your laptop

```bash
coder ssh -t hc -- bash -lc 'minion tui'                # or: minion attach supervisor
coder port-forward hc --tcp 8787:8787                   # the web page (WEB_PORT), in its own terminal
```

With plain `ssh`: `ssh -t <host> minion tui`, and `ssh -L 8787:127.0.0.1:8787 <host>` for the web page. Slack works as before. On the new machine, `local` means that machine: new workers run there unless a project or `spawn --host` names a Coder host.

If you forward to a different laptop port, such as `ssh -L 9888:127.0.0.1:8787 <host>`, set `WEB_BASE_URL=http://127.0.0.1:9888` in the supervisor's `~/.minion/config` and restart the TUI. Press `w` in the TUI and open the sign-in link on your laptop. Then select a research task and press `v` to get its report link. Both links use the same browser address.

### Moving back

On the remote machine, `minion home export --moving-to laptop --out ~/minion-home.tgz`. On the laptop:

```bash
coder ssh hc -- cat minion-home.tgz > minion-home.tgz && coder ssh hc -- rm minion-home.tgz
minion home import minion-home.tgz --force    # the laptop's old home is kept aside
```

The workspace you came from becomes a Coder host again, and the workers running there keep going. The import lists the projects that now default to the laptop; set their host in `projects.conf` if they should keep running on the workspace.

## Tests

```bash
tests/run.sh                           # unit tests, then all scenarios in parallel
tests/run.sh --unit                    # pure rules and formatting, no workers
tests/run.sh --list                    # available scenarios
tests/run.sh review                    # one scenario on its own
tests/run.sh --filter '^(ship|web)$'   # match scenario names with an extended regex
SMOKE_TIMING=1 tests/run.sh            # per-check timings and total awake/clock time
```

Each scenario uses fake agents, a disposable minion home and a private tmux server.
Use `KEEP=1` to keep its temporary files. A step that exceeds `SMOKE_STEP_SECS`
(default 120 seconds) fails under the last check's name and the watchdog kills
its child commands. On macOS the runner holds off idle sleep with `caffeinate`.
A closed lid on battery can still suspend the run.

The [coverage map](tests/coverage-map.md) lists where each original smoke
check runs today.

## Status

Prototype. Verified by `tests/run.sh` (fake agents) and a live local trial with real Claude and Codex agents (see "Live trial" in [docs/design.md](docs/design.md)). Not yet exercised: real GitHub PRs and babysitting, reviews of real PRs, Coder hosts, Slack, and running minion itself on Linux (the code avoids macOS-only tools, and `minion home move` is tested with a stand-in for `coder ssh`).

Note: minion records trust for the folders it creates in `~/.claude.json` and `~/.codex/config.toml` so agents start unattended; set `TRUST_MINION_FOLDERS=0` to turn that off.

## License

MIT; see [LICENSE](LICENSE).
