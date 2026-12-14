"""minion's terminal UI: the supervisor and every task in a list (💻 local or
☁️ Coder worker; 🚢 ship, 🔬 research or 👀 review), the selected row's facts
(its summary, where it runs, its type, agent and model, PRs, branch, mode,
state; the supervisor's agent and model) and status log (or the supervisor's
recent messages) beside it, and keys to look closer: Enter on a worker shows
its output in `less` (`minion tail <id> --all | less -R +F`, q comes back),
Enter on the supervisor attaches to it (that's how you talk to it), `t` takes a
worker over (`minion take`), `e` edits a headless worker's worktree (`minion
edit`), `w` shows the web UI sign-in link, `v` shows a research task's report
link, `d` downloads a research or review task's report as markdown
(`minion report <id> --save`, report.md to
~/Downloads), `m` writes a message in your editor and sends it (`minion
send <id> -`), and `x` closes a worker after you confirm (`minion done <id>`;
if it has work that hasn't landed, a second confirmation, typing the task's id,
runs `minion done <id> --discard`).

Standard library only, like web/server.py. All data comes from `minion status
--json`, `minion status supervisor` and local files under MINION_HOME, so local
and Coder workers look the same; nothing here talks to a host until you look at
a worker's output, go into a session, download a report or send a message, and
then a "Connecting to ☁️ ..." line explains the wait for Coder. Apart from `m`,
the TUI sends no messages and changes no task state itself; `x` changes it only
through `minion done`.
"""
import time

STARTED = time.monotonic()  # before the other imports, for the timing log

import curses
import json
import locale
import os
import re
import shlex
import signal
import subprocess
import sys
import tempfile
import threading
import unicodedata
from pathlib import Path
from urllib.parse import urlsplit

MINION = os.environ.get("MINION_BIN", "minion")
HOME = Path(os.environ.get("MINION_HOME", Path.home() / ".minion"))
ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
LIVE = {"starting", "working", "paused", "needs-decision", "blocked", "pr", "ready"}
BAD = {"needs-decision", "blocked", "failed"}
GOOD = {"ready", "done", "merged", "report ready"}
WARN = {"paused", "pr"}
LIST_W = 34
LABEL_W = 10  # the detail pane's fact labels
REFRESH_MS = 3000
KEYS = "w web UI · enter view output · t take over · e edit · v report · d download · m message · x close · r refresh · q quit"
# Two-cell icons: where a worker runs, and its kind. PLAIN_ICONS stand in when the
# terminal can't draw emoji.
KIND_ICONS = {"ship": "🚢", "research": "🔬", "review": "👀"}
ICONS = {"local": "💻", "remote": "☁️", **KIND_ICONS}
PLAIN_ICONS = {"local": "L", "remote": "R", "ship": "sh", "research": "rs", "review": "rv"}
# Single-cell stand-ins for the agents' logos (Anthropic, OpenAI, Google), drawn before
# the agent's name when emoji are on; with them off, the name alone.
AGENT_MARKS = {"claude": "✻", "codex": "֎", "antigravity": "✦"}
TYPES = {"ship": "ship (code change → PR)", "research": "research (investigation → report)",
         "review": "review (reviews a PR)"}
SUPERVISOR = {"id": "supervisor", "state": ""}
CTRL_RE = re.compile("[\x00-\x08\x0a-\x1f\x7f\x80-\x9f]")
WEB_BASE_ERROR = "Set WEB_BASE_URL to an HTTP or HTTPS address without sign-in details."


def timing_file(value, home):
    """Where MINION_TUI_TIMING sends timings: an absolute path as given, any other
    value but 0 to state/tui-timing.log (as timing_log in lib/common.sh), or None."""
    if value in ("", "0"):
        return None
    return Path(value) if value.startswith("/") else home / "state" / "tui-timing.log"


TIMING = timing_file(os.environ.get("MINION_TUI_TIMING", ""), HOME)


def tlog(what, since):
    """One timing line (MINION_TUI_TIMING): the milliseconds since `since`, a
    time.monotonic() mark, and what took them. The minion commands the TUI runs
    inherit MINION_TUI_TIMING and add their own lines (bash[pid]) to the file."""
    if TIMING is None:
        return
    try:
        TIMING.parent.mkdir(parents=True, exist_ok=True)
        with TIMING.open("a") as f:
            f.write(f"{time.strftime('%H:%M:%S')} tui[{os.getpid()}] {(time.monotonic() - since) * 1000:6.0f}ms {what}\n")
    except OSError:
        pass


def run(*args, timeout=30):
    t = time.monotonic()
    p = subprocess.run([MINION, *args], capture_output=True, text=True, timeout=timeout,
                       env={**os.environ, "MINION_FROM": "tui"})
    tlog(f"minion {' '.join(args[:2])} (exit {p.returncode})", t)
    return p.returncode, p.stdout, p.stderr


# ---- pure helpers (tested by tests/unit/ui.py without a terminal) ----

def clean(text):
    """Untrusted text as plain text: tabs stay, other control characters become '?'."""
    return CTRL_RE.sub("?", str(text))


def build_rows(tasks):
    """The supervisor row, then one row per task with a usable id."""
    return [SUPERVISOR] + [t for t in tasks if isinstance(t, dict) and ID_RE.match(str(t.get("id", "")))]


def live_count(tasks):
    return sum(1 for t in tasks if t.get("state") in LIVE)


def state_tone(state):
    return "bad" if state in BAD else "good" if state in GOOD else "warn" if state in WARN else None


def shown_state(task):
    """The state as the list and facts show it: a finished research task stays open
    until you close it, so its done reads "report ready" (as on the web page)."""
    state = str(task.get("state", ""))
    if state == "done" and kind_of(task) == "research" and not is_closed(task):
        return "report ready"
    return state


def kind_of(task):
    """The task's kind: "ship", "research", "review", or "?" when missing."""
    return str(task.get("kind") or "?")


def is_headless(task):
    return task.get("mode") == "headless"  # as in bin/minion: anything else is interactive


def action(row, key):
    """What a key does on a row: (confirmation prompt or None, action args), or
    None, or (why it isn't available, None) to show on the footer."""
    tid = row["id"]
    if key == "enter":
        return None, ["attach", tid] if tid == "supervisor" else ["tail", tid, "--all"]
    if key == "t" and tid != "supervisor":
        if is_headless(row) and row.get("take") != "live":  # already taken: just go back in
            return (f"Take over {tid}? Minion pauses its messages until you exit or run "
                    f"minion release {tid}. [y/N]"), ["take", tid]
        return None, ["take", tid]
    if key == "e":
        if tid == "supervisor":
            return "the supervisor has no worktree to edit", None
        if kind_of(row) == "review":
            return "review tasks keep the PR head read-only; nothing to edit", None
        if not is_headless(row):
            return f"{tid} runs interactively; talk to it with: minion attach {tid} --write", None
        return (f"Edit {tid}'s worktree? It goes on hold after its current turn until you "
                f"exit the shell. [y/N]"), ["edit", tid]
    if key == "v":
        if tid == "supervisor" or kind_of(row) != "research":
            return "only research tasks have a report page", None
        return None, ["report-link", tid]
    if key == "d":  # the markdown report, which research and review tasks both write
        if tid == "supervisor" or kind_of(row) not in ("research", "review"):
            return "only research and review tasks have a report", None
        return None, ["report", tid, "--save"]
    if key == "x":
        if tid == "supervisor":
            return "the supervisor can't be closed; stop everything with: minion down", None
        if is_closed(row):
            return f"{tid} is already closed", None
        return close_prompt(tid), ["done", tid]
    return None


def web_base_url(base):
    """Validate the browser address before printing a link or adding a token."""
    if re.search(r"[\s\x00-\x1f\x7f-\x9f\\?#]", base):
        return None
    try:
        parsed = urlsplit(base)
        if parsed.scheme in ("http", "https") and parsed.hostname and parsed.username is None and parsed.port != 0:
            return base.rstrip("/")
    except ValueError:
        pass
    return None


def report_url(base, tid):
    base = web_base_url(base)
    return f"{base}/report/{tid}" if base and ID_RE.fullmatch(tid) else None


def is_closed(task):
    """Cleaned up by `minion done`: archived, or in state closed."""
    return str(task.get("archived", "")) == "1" or task.get("state") == "closed"


def close_prompt(tid):
    return f"Close {tid}? This stops the worker and removes its worktree. [y/N]"


def discard_prompt(tid, reason):
    """The second, stronger confirmation after `minion done` refused."""
    return (f"Not closed: {reason}. To throw that work away and close {tid}, "
            f"type {tid} and press Enter (anything else cancels): ")


def close_result(code, out, err):
    """What `minion done <id>` said: ("ok", its last line), ("refused", why: work
    that hasn't landed, so --discard would close it), or ("failed", the error)."""
    if code == 0:
        return "ok", (out.strip().splitlines() or ["closed"])[-1]
    last = re.sub(r"^minion: ", "", (err.strip().splitlines() or [""])[-1])
    m = re.match(r"^not cleaning up [^:]+: (.*?)(?: \(use --discard.*\))?$", last)
    if m:
        return "refused", m.group(1)
    return "failed", last or f"minion done failed ({code})"


def message_template(tid):
    """What the editor opens with for `m`: an empty line to write on, then comments."""
    if tid == "supervisor":
        how = "# It reaches the supervisor as your instruction, tagged tui:."
    else:
        how = f"# Delivered as {tid}'s next turn; it doesn't interrupt the current one."
    return (f"\n# Message to {tid}. Lines starting with # are left out.\n{how}\n"
            "# Save it empty, or quit the editor with an error (:cq in vi), to cancel.\n")


def message_text(text):
    """The message from the edited file: lines starting with # removed, blank lines
    around it trimmed; None when nothing is left (cancel)."""
    kept = "\n".join(line for line in text.splitlines() if not line.startswith("#")).strip()
    return kept or None


def editor_command(env):
    """$VISUAL, then $EDITOR, then vi, split like a shell would ("code -w" works)."""
    for name in ("VISUAL", "EDITOR"):
        try:
            words = shlex.split(env.get(name, ""))
        except ValueError:
            words = []
        if words:
            return words
    return ["vi"]


def send_argv(tid, minion=MINION):
    """How `m` sends: the text goes on stdin, so it may hold anything."""
    return [minion, "send", tid, "-"]


BACK_PROMPT = "Press Enter to go back to minion tui."


def wait_for_enter():
    """Keep output on screen until Enter, before curses redraws."""
    try:
        print(f"\n{BACK_PROMPT}", end="", flush=True)
        with open("/dev/tty") as tty:
            tty.readline()
    except (OSError, KeyboardInterrupt):
        pass


def session_command(args, in_tmux, minion=MINION, home=HOME, note=None):
    """The argv that goes into a session. Inside tmux, a new window runs it
    (tmux refuses a nested attach in this pane); TMUX is unset there so a local
    `tmux attach` nests instead of refusing, and MINION_HOME is passed on since the
    window gets the tmux server's environment, not ours. `note` (the connecting
    line) is printed first in that window; outside tmux the caller prints it."""
    if not in_tmux:
        return [minion, *args]
    cmd = " ".join(shlex.quote(a) for a in ["env", "-u", "TMUX", f"MINION_HOME={home}", minion, *args])
    if note:
        cmd = f"printf '%s\\n' {shlex.quote(note)}; {cmd}"
    if args[0] == "edit":  # keep the window open on what was sent (or why not) until Enter
        cmd = f"{cmd}; printf '\\n%s' {shlex.quote(BACK_PROMPT)}; read _"
    return ["tmux", "new-window", "-n", args[-1], cmd]


def view_command(args, minion=MINION, note=None):
    """(the output command, the pager command) for Enter on a worker:
    `minion tail <id> --all | less -R +F`. less opens at the end and follows new
    output; Ctrl-C stops following, F resumes, q comes back. The connecting line,
    if any, is the first line less shows, so it stays up while coder ssh connects."""
    tail = [minion, *args]
    if note:
        tail = ["sh", "-c", 'printf "%s\\n" "$1"; shift; exec "$@"', "sh", note, *tail]
    return tail, ["less", "-R", "+F", f"-Ps{args[1]} · F follow · Ctrl-C stop following · q back"]


def host_transport(host, conf):
    """As host_transport in lib/host.sh: "local", "coder:<workspace>", or None for
    a host hosts.conf (its text is `conf`) doesn't list as coder:<workspace>."""
    if host == "local":
        return "local"
    for line in conf.splitlines():
        words = line.split()
        if words and words[0] == host and not line.startswith("#"):
            t = words[1] if len(words) > 1 else ""
            return t if t.startswith("coder:") and len(t) > 6 else None
    return None


def place(transport):
    """Where a worker runs, from its transport: "local", "remote" or None (unknown)."""
    return "local" if transport == "local" else "remote" if transport else None


def emoji_ok(env, encoding):
    """Draw emoji icons (💻, 🚢, ...) only on a UTF-8 terminal, unless MINION_TUI_EMOJI=0."""
    return env.get("MINION_TUI_EMOJI", "1") not in ("0", "no", "off") and "utf" in encoding.lower().replace("-", "")


def icon(where, emoji):
    """The icon for a place ("local", "remote") or a kind ("ship", "research", "review")."""
    return (ICONS if emoji else PLAIN_ICONS).get(where, "?")


def agent_mark(agent, emoji):
    """The agent's logo stand-in and a space ("✻ "), or "" (emoji off, other agents)."""
    mark = AGENT_MARKS.get(agent) if emoji else None
    return mark + " " if mark else ""


def runs_on(host, transport):
    """The text after the icon on the "Runs on" line."""
    if transport == "local":
        return "local (this machine)"
    if transport:
        return f"{host} (Coder workspace {transport[6:]})"
    return f"{host} (not in hosts.conf)"


def connecting_line(host, transport, emoji):
    """Shown before a command that reaches a Coder host; None for local workers."""
    if not transport or transport == "local":
        return None
    return f"Connecting to {icon('remote', emoji)} {runs_on(host, transport)}{'…' if emoji else '...'}"


def hms(epoch):
    try:
        return time.strftime("%H:%M:%S", time.localtime(int(epoch)))
    except (ValueError, OverflowError, OSError):
        return "--:--:--"


def status_lines(text, limit=100):
    """A status file's last lines, `<epoch> <text>`, as `HH:MM:SS <text>`."""
    out = []
    for line in text.splitlines()[-limit:]:
        at, _, rest = line.partition(" ")
        out.append(f"{hms(at)} {clean(rest)}" if at.isdigit() else clean(line))
    return out


def pr_lines(task):
    prs = task.get("prs") or []
    if prs:
        return [f"{p.get('url', '')}{' (' + p['state'] + ')' if p.get('state') else ''}" for p in prs]
    return [task["pr"]] if task.get("pr") else []


def agent_text(rec, supervisor=False):
    """The agent and model a worker (or the supervisor) runs with, and where each
    came from: "claude (from config WORKER_AGENT) · model: opus (from project p)".
    `rec` is a task's meta (agent_from/model_from are recorded at spawn: flag,
    project, config or default; older tasks have none and show no source), or
    for the supervisor `minion status supervisor`, both always from config."""
    role = "SUPERVISOR" if supervisor else "WORKER"

    def source(what, frm):
        if supervisor or frm == "config":
            return f" (from config {role}_{what.upper()})"
        if frm == "flag":
            return f" (from spawn --{what})"
        if frm == "project":
            return f" (from project {rec.get('project', '?')})"
        return ""

    agent = rec.get("agent") or "?"
    model = rec.get("model") or ""
    if model:
        mtext = model + source("model", rec.get("model_from", ""))
    elif supervisor:
        mtext = "agent default (no model set in config)"
    elif rec.get("model_from") == "default":
        mtext = "agent default (no model set)"
    else:
        mtext = "agent default"
    return f"{agent}{source('agent', rec.get('agent_from', ''))} · model: {mtext}"


def parse_record(text):
    """key=value lines (a task's meta, `minion status supervisor`) as a dict."""
    out = {}
    for line in text.splitlines():
        k, sep, v = line.partition("=")
        if sep and k and " " not in k:
            out[k] = v
    return out


def take_turn(task):
    """The live take-over state `minion status --json` reports (`take`: live,
    pending, editing), in mode_text's terms. Read on the worker's host, so it
    holds for Coder workers too."""
    return {"live": "interactive", "pending": "pending", "editing": "editing"}.get(task.get("take"), "")


def waiting_text(n):
    return f"{n} message{'' if n == 1 else 's'} waiting" if isinstance(n, int) and n > 0 else ""


def mode_text(task, turn=""):
    """headless, interactive, or taken over (a headless worker someone took;
    `turn` is take_turn's), with the messages waiting in its inbox, if any."""
    waiting = waiting_text(task.get("queued"))
    if not is_headless(task):
        return "interactive" + (f" · {waiting}" if waiting else "")
    if turn == "pending":
        return "headless (take-over pending: waits for the turn to end)"
    if turn == "editing":
        return "headless (on hold: minion edit)" + (f" · {waiting}" if waiting else "")
    if turn == "interactive":
        return ("taken over" + (f" · {waiting}" if waiting else "")
                + f" · end it: /exit or Ctrl-D in its session, or minion release {task.get('id', '<id>')}")
    return "headless"


def take_tag(task, long=False):
    """The take-over marker for the list row (short) and the detail header (long),
    with the messages waiting, and whether it is loud (taken over) or quiet
    (pending, on hold for an edit); None when there is none. The web page's
    takeBadge says the same."""
    if not is_headless(task):
        return None
    take, n = task.get("take"), task.get("queued")
    n = n if isinstance(n, int) and n > 0 else 0
    if take == "live":
        text = "TAKEN OVER" if long else "TAKEN"
    elif take == "pending":
        return ("TAKE-OVER PENDING" if long else "taking"), False
    elif take == "editing":
        text = "ON HOLD: EDIT" if long else "edit"
    else:
        return None
    if n:
        text += f" · {waiting_text(n)}" if long else f" +{n}"
    return text, take == "live"


def usage_lines(usage):
    if not usage:
        return [("Usage:", None, "unavailable")]

    def value(key):
        n = usage.get(key)
        return f"{n:,}" if n is not None else "unavailable"

    scope = "headless turns"
    if usage.get("turns") is not None:
        scope = f"tokens reported for {value('token_turns')}/{value('turns')} headless turns"
    lines = [
        ("Usage:", None, f"{value('input_tokens')} in · {value('output_tokens')} out ({scope})"),
        ("Cache:", None, f"{value('cache_read_input_tokens')} read · {value('cache_write_input_tokens')} written"),
    ]
    context = f"{value('context_latest_tokens')} latest"
    if usage.get("context_sample_turn") not in (None, usage.get("turns")):
        context += f" (turn {value('context_sample_turn')})"
    context += f" · {value('context_peak_tokens')} peak"
    if usage.get("context_window_tokens") is not None:
        context += f" · {value('context_window_tokens')} reported window"
    lines.append(("Context:", None, context))
    deliveries = usage.get("inbox_deliveries")
    if deliveries is None:
        inbox = "inbox deliveries unavailable"
    else:
        inbox = (f"inbox deliveries: {deliveries['steering']:,} steering · "
                 f"{deliveries['watcher']:,} watcher · {deliveries['unknown']:,} unknown")
    lines.append(("Messages:", None, inbox))
    if usage.get("system_turns_observed") is not None:
        lines.append(("", None, f"{value('system_turns_observed')} observed system turns"))
    return lines


def fact_lines(task, transport, turn="", emoji=False):
    """The detail pane's facts, one per line: (label, where for an icon or None, text)."""
    kind = kind_of(task)
    # The summary set at spawn (tasks from before summaries have none).
    out = [("Summary:", None, task["summary"])] if task.get("summary") else []
    out += [("Runs on:", place(transport) or "unknown", runs_on(task.get("host", "?"), transport)),
            ("Type:", kind if kind in KIND_ICONS else None, TYPES.get(kind, kind)),
            ("Project:", None, task.get("project", "?")),
            ("Agent:", None, agent_mark(task.get("agent"), emoji) + agent_text(task))]
    if "usage" in task:
        out += usage_lines(task["usage"])
    if kind == "review":
        out.append(("Reviews:", None, task.get("review_pr") or "?"))
        out.append(("Report:", None, "d download (markdown)"))
    if kind == "research":
        out.append(("Report:", None, "v show link · d download (markdown)"))
    prs = pr_lines(task)
    if prs or kind == "ship":
        for k, p in enumerate(prs or ["(none yet)"]):
            out.append(("PR:" if k == 0 else "", None, p))
    out += [("Branch:", None, task.get("branch", "?")),
            ("Mode:", None, mode_text(task, turn)),
            ("State:", None, state_fact(task))]
    return out


def state_fact(task):
    shown = shown_state(task)
    if shown == "report ready":
        return "report ready (finished; open until you close it with x)"
    return shown or "?"


def task_status(tid):
    st = HOME / "tasks" / tid / "status"
    try:
        return status_lines(st.read_text(errors="replace"))
    except OSError:
        return []


def supervisor_messages(limit=40):
    """Most recent supervisor inbox messages, read or unread, newest last (as web/server.py)."""
    files = []
    for d in (HOME / "supervisor/inbox/handled", HOME / "supervisor/inbox"):
        if d.is_dir():
            files += [f for f in d.iterdir() if f.suffix == ".msg"]
    files.sort(key=lambda f: f.name)
    out = []
    for f in files[-limit:]:
        try:
            out.append({"at": int(f.name.split("-")[0]), "text": f.read_text(errors="replace"),
                        "unread": f.parent.name == "inbox"})
        except (OSError, ValueError):
            pass
    return out


def cells(ch):
    """Terminal columns a character takes: 2 for wide ones (emoji, East Asian wide),
    0 for combining marks and format characters (zero-width joiner, the emoji
    selector U+FE0F, which drawn() leaves out), 1 otherwise."""
    if unicodedata.combining(ch) or unicodedata.category(ch) in ("Mn", "Me", "Cf"):
        return 0
    return 2 if unicodedata.east_asian_width(ch) in "WF" else 1


def text_width(text):
    return sum(cells(c) for c in text)


def drawn(text):
    """Text as put() writes it: tabs as spaces and no variation selectors, so a
    character such as ☁️ is drawn as one cell both by curses and the terminal
    (with U+FE0F curses counts one cell where the terminal draws two, shifting
    the rest of the row past the pane)."""
    return re.sub("[\ufe0e\ufe0f]", "", text).expandtabs(4)


def fit(text, width):
    """The longest start of `text` that takes at most `width` columns."""
    used = 0
    for i, c in enumerate(text):
        used += cells(c)
        if used > width:
            return text[:i]
    return text


def wrap(text, width):
    """Text as lines of at most `width` terminal columns (wide characters count
    two): at spaces or after hyphens where it can (as textwrap), mid-word where a
    word is longer than a line."""
    width = max(width, 10)
    lines = []
    for word in re.findall(r"\s+|-*[^\s-]+-*|-+", drawn(text)):
        cur = lines[-1] if lines else None
        if cur is not None and text_width(cur) + text_width(word) <= width:
            lines[-1] = cur + word
        elif word.isspace():
            continue  # a line break eats the spaces at it
        else:
            if cur is not None and text_width(word) > width:  # a long word fills the rest of the line first
                head = fit(word, width - text_width(cur))
                lines[-1] = cur + head
                word = word[len(head):]
            while text_width(word) > width:
                head = fit(word, width) or word[0]
                lines.append(head)
                word = word[len(head):]
            if word:
                lines.append(word)
    return [line.rstrip() for line in lines] or [""]


# ---- the screen ----

class App:
    def __init__(self, scr):
        self.scr = scr
        self.tasks = []
        self.rows = [SUPERVISOR]
        self.sel = "supervisor"
        self.top = 0
        self.flash = ""
        self.colors = {}
        self.hosts_conf = ""
        self.supervisor = {}  # `minion status supervisor`: its agent and model
        self.icons = []  # emoji to paint after curses: (y, x, text, reverse)
        # Refreshes run in a thread (see refresh_data), so the screen never waits on them.
        self.loaded = False  # a refresh has brought the task list
        self.lock = threading.Lock()
        self.fetching = False
        self.fetched = None  # a finished fetch() for the main loop to apply
        self.again = False  # refresh once more when the running one ends
        self.due = 0.0  # time.monotonic() of the next periodic refresh
        self.back_at = None  # (when, what) on coming back from a command, for the timing log
        self.setup_colors()
        self.setup_emoji()

    def setup_colors(self):
        try:
            if not curses.has_colors():
                return
            curses.start_color()
            curses.use_default_colors()
            for n, (tone, c) in enumerate((("bad", curses.COLOR_RED), ("good", curses.COLOR_GREEN),
                                           ("warn", curses.COLOR_YELLOW)), 1):
                curses.init_pair(n, c, -1)
                self.colors[tone] = curses.color_pair(n)
        except curses.error:
            self.colors = {}

    def setup_emoji(self):
        """Emoji are written to the terminal after curses has drawn, into two cells
        curses keeps blank: curses counts ☁️ as one cell (☁ plus a zero-width
        selector) where terminals draw two, which would shift the rest of the row.
        Without UTF-8 or cursor addressing, plain letters stand in (PLAIN_ICONS)."""
        self.emoji = False
        try:
            self.cup = curses.tigetstr("cup")
            self.sgr0 = curses.tigetstr("sgr0") or b""
            self.rev = curses.tigetstr("rev") or b""
            self.emoji = bool(self.cup) and emoji_ok(os.environ, locale.getpreferredencoding(False))
        except curses.error:
            pass

    def refresh_data(self, cached=False):
        """Start a refresh in a thread; the main loop applies it when it ends (see
        apply_fetched), so drawing and keys never wait on minion status, which takes
        a coder ssh round trip when a Coder host's cache is stale. One runs at a
        time: asked while one runs, another follows it. cached: Coder hosts'
        live state as last seen, never connecting (the first paint)."""
        if self.fetching:
            self.again = True
            return
        self.fetching = True

        def work():
            try:
                got = fetch(cached)
            except Exception as e:  # never leave self.fetching set
                got = {"started": 0, "hosts_conf": self.hosts_conf, "error": f"{type(e).__name__}: {e}"}
            with self.lock:
                self.fetched = got

        threading.Thread(target=work, daemon=True).start()

    def apply_fetched(self):
        """Apply a finished refresh, if there is one; True when there was."""
        with self.lock:
            got, self.fetched = self.fetched, None
        if got is None:
            return False
        self.fetching = False
        self.due = time.monotonic() + REFRESH_MS / 1000
        self.hosts_conf = got["hosts_conf"]
        if "error" in got:
            self.flash = clean(f"status failed: {got['error']}")
        else:
            first = not self.loaded
            self.tasks, self.supervisor, self.loaded = got["tasks"], got["supervisor"], True
            self.rows = build_rows(self.tasks)
            if self.selected() is None:
                self.sel = "supervisor"
            if first:
                tlog(f"tasks shown: {len(self.tasks)} task(s)", STARTED)
        if self.back_at and got["started"] >= self.back_at[0]:
            tlog(f"back from minion {self.back_at[1]}: fresh data", self.back_at[0])
            self.back_at = None
        if self.again:
            self.again = False
            self.refresh_data()
        return True

    def transport(self, task):
        return host_transport(str(task.get("host", "")), self.hosts_conf)

    def turn(self, task):
        return take_turn(task)

    def take_attr(self, loud, mark=0):
        """Taken over: bold, reversed against the row (yellow where there's colour);
        pending and on hold: the same colour, dim."""
        tone = self.colors.get("warn", 0)
        return (tone | curses.A_BOLD | (mark ^ curses.A_REVERSE)) if loud else (tone | curses.A_DIM | mark)

    def selected(self):
        return next((r for r in self.rows if r["id"] == self.sel), None)

    def index(self):
        return next((i for i, r in enumerate(self.rows) if r["id"] == self.sel), 0)

    def put(self, y, x, text, attr=0, width=None):
        h, w = self.scr.getmaxyx()
        if y < 0 or y >= h or x >= w:
            return
        room = w - x - (1 if y == h - 1 else 0)  # the bottom-right cell can't be written
        if width is not None:
            room = min(room, width)
        if room <= 0:
            return
        try:  # cut to the columns the text may take, so it never runs into the next pane or row
            self.scr.addstr(y, x, fit(drawn(text), room), attr)
        except curses.error:
            pass

    def put_icon(self, y, x, where, attr=0, width=2):
        """A two-cell icon for where a worker runs or its kind (see setup_emoji)."""
        text = icon(where, self.emoji)
        if not self.emoji or width < 2:
            self.put(y, x, text.ljust(2), attr, width)
            return
        h, w = self.scr.getmaxyx()
        if y < 0 or y >= h - 1 or x + 2 > w:
            return
        self.put(y, x, "  ", attr)
        self.icons.append((y, x, text, bool(attr & curses.A_REVERSE)))

    def paint_icons(self):
        if not self.icons:
            return
        try:
            out = []
            for y, x, text, rev in self.icons:
                out.append(curses.tparm(self.cup, y, x) + self.sgr0 + (self.rev if rev else b"")
                           + text.encode() + self.sgr0)
            out.append(curses.tparm(self.cup, *self.scr.getyx()))  # back where curses left the cursor
            os.write(sys.stdout.fileno(), b"".join(out))
        except (curses.error, OSError):
            pass

    def draw(self):
        self.scr.erase()
        self.icons = []
        h, w = self.scr.getmaxyx()
        if h < 3 or w < 10:
            self.put(0, 0, "too small")
            self.scr.refresh()
            return
        n = len(self.tasks)
        title = f"{n} task(s), {live_count(self.tasks)} active" if self.loaded else "loading tasks…" if self.emoji else "loading tasks..."
        self.put(0, 0, f"minion · {title}", curses.A_BOLD)
        list_w = w if w < 80 else LIST_W
        body = h - 2
        i = self.index()
        if i < self.top:
            self.top = i
        elif i >= self.top + body:
            self.top = i - body + 1
        self.top = max(0, min(self.top, max(0, len(self.rows) - body)))
        for k, row in enumerate(self.rows[self.top:self.top + body]):
            y = 1 + k
            mark = curses.A_REVERSE if row["id"] == self.sel else 0
            label = f" {row['id']}" if row["id"] == "supervisor" else f"       {row['id']}"
            self.put(y, 0, label.ljust(list_w - 1), mark, list_w - 1)
            if row["id"] != "supervisor":
                self.put_icon(y, 1, place(self.transport(row)) or "unknown", mark, list_w - 2)
                if kind_of(row) in KIND_ICONS:
                    self.put_icon(y, 4, kind_of(row), mark, list_w - 5)
            state = clean(shown_state(row))
            if state:
                tag = take_tag(row)
                shown = (tag[0] + " " if tag else "") + state
                x = max(len(label) + 1, list_w - 1 - len(shown) - 1)
                if tag:  # the marker wins over a long id's tail
                    x = max(13, min(x, list_w - 1 - len(shown) - 1))  # keeps the id's first 5 letters
                    self.put(y, x - 1, " " * (list_w - x), mark)
                    self.put(y, x, tag[0], self.take_attr(tag[1], mark), list_w - 1 - x)
                    x += len(tag[0]) + 1
                self.put(y, x, state, mark | self.colors.get(state_tone(state), 0), list_w - 1 - x)
        if w >= 80:
            for y in range(1, h - 1):
                self.put(y, LIST_W, "│")
            self.draw_detail(1, LIST_W + 2, body, w - LIST_W - 3)
        self.put(h - 1, 0, self.flash or KEYS, curses.A_BOLD if self.flash else curses.A_DIM)
        self.scr.refresh()
        self.paint_icons()

    def draw_detail(self, y0, x0, height, width):
        """Fixed lines on top, then the log (or messages), newest at the bottom."""
        row = self.selected() or SUPERVISOR
        head, body = [], []  # (label, where for an icon or None, text, attr)
        if row["id"] == "supervisor":
            for t in (["No tasks."] if self.loaded and not self.tasks else []) + ["supervisor · Enter to talk to it"]:
                head += [("", None, s, curses.A_BOLD) for s in wrap(t, width)]
            if self.supervisor:
                head += [("", None, s, 0) for s in wrap(clean("Agent: " + agent_mark(self.supervisor.get("agent"), self.emoji)
                                                                 + agent_text(self.supervisor, True)), width)]
            msgs = supervisor_messages()
            if not msgs:
                body.append(("", None, "(no messages yet)", curses.A_DIM))
            for m in msgs:
                attr = curses.A_BOLD if m["unread"] else 0
                for para in f"{hms(m['at'])} {m['text'].strip()}".splitlines():
                    body += [("", None, s, attr) for s in wrap(clean(para), width)]
        else:
            tag = take_tag(row, long=True)
            if tag:
                head.append(("", None, fit(f" {tag[0]} " if tag[1] else tag[0], width), self.take_attr(tag[1])))
            for label, where, text in fact_lines(row, self.transport(row), self.turn(row), self.emoji):
                tx = LABEL_W + (3 if where else 0)
                for k, s in enumerate(wrap(clean(text), width - tx)):
                    head.append((label if k == 0 else "", where if k == 0 else None, s, 0))
            log = task_status(row["id"])
            if not log:
                body.append(("", None, "(nothing yet)", curses.A_DIM))
            for s in log:
                body += [("", None, part, 0) for part in wrap(s, width)]
        head = head[:max(1, height - 3)] + [("", None, "", 0)]
        room = height - len(head)
        lines = head + (body[-room:] if room > 0 else [])
        fact = row["id"] != "supervisor"
        for k, (label, where, text, attr) in enumerate(lines[:height]):
            y, x = y0 + k, x0
            if fact and k < len(head) and (label or where or not attr):
                self.put(y, x, label, curses.A_BOLD, width)
                x += LABEL_W
                if where:
                    self.put_icon(y, x, where, 0, width - LABEL_W)
                    x += 3
            self.put(y, x, text, attr, width - (x - x0))

    def ask(self, prompt):
        self.flash = clean(prompt)
        self.draw()
        self.scr.timeout(-1)
        key = self.scr.getch()
        self.scr.timeout(REFRESH_MS)
        self.flash = ""
        return key in (ord("y"), ord("Y"))

    def read_line(self, prompt):
        """A typed answer, drawn on the bottom lines (the prompt wrapped to the
        width, then what is typed): the text on Enter, None on Esc."""
        typed = ""
        self.scr.timeout(-1)
        try:
            curses.curs_set(1)
        except curses.error:
            pass
        try:
            while True:
                self.flash = " "
                self.draw()
                h, w = self.scr.getmaxyx()
                lines = wrap(clean(prompt + typed), w - 1)[-max(1, h - 1):]
                for k, line in enumerate(lines):
                    y = h - len(lines) + k
                    self.put(y, 0, " " * (w - 1))
                    self.put(y, 0, line, curses.A_BOLD)
                self.scr.refresh()
                key = self.scr.get_wch()
                if key in ("\n", "\r", curses.KEY_ENTER):
                    return typed
                if key == "\x1b":
                    return None
                if key in (curses.KEY_BACKSPACE, "\x7f", "\b"):
                    typed = typed[:-1]
                elif isinstance(key, str) and key.isprintable():
                    typed += key
        except (curses.error, KeyboardInterrupt):
            return None
        finally:
            try:
                curses.curs_set(0)
            except curses.error:
                pass
            self.scr.timeout(REFRESH_MS)
            self.flash = ""

    def close_task(self, tid):
        """`x`, once confirmed: `minion done <id>`. If it refuses because of work that
        hasn't landed, say why and ask for the id typed out before `--discard`."""
        result = self.run_done(tid)
        if result[0] == "refused":
            typed = self.read_line(discard_prompt(tid, result[1]))
            if typed is None or typed.strip() != tid:
                self.flash = clean(f"cancelled: {tid} is still open")
                self.refresh_data()
                return
            result = self.run_done(tid, "--discard")
        kind, text = result
        self.flash = clean(text if kind == "ok" else f"close failed: {text}")
        self.refresh_data()

    def run_done(self, tid, *more):
        note = self.note(["done", tid])
        self.flash = note or f"closing {tid}{'…' if self.emoji else '...'}"
        self.draw()
        try:
            return close_result(*run("done", tid, *more, timeout=300))
        except (OSError, subprocess.SubprocessError) as e:
            return "failed", str(e)

    def note(self, args):
        """The connecting line for a command on a worker that runs on a Coder host."""
        task = next((t for t in self.tasks if t.get("id") == args[1]), None) if args[1] != "supervisor" else None
        if task is None:
            return None
        note = connecting_line(str(task.get("host", "")), self.transport(task), self.emoji)
        return clean(note) if note else None

    def enter_session(self, args):
        note = self.note(args) if args[0] != "edit" else None  # minion edit says it itself, before its first remote call
        if args[0] == "tail":  # read-only: the output in less, on this terminal, inside tmux or not
            curses.endwin()
            code, err = view_output(*view_command(args, note=note))
            self.back(code, err, args)
            return
        in_tmux = bool(os.environ.get("TMUX"))
        argv = session_command(args, in_tmux, note=note)
        if in_tmux:
            p = subprocess.run(argv, capture_output=True, text=True)
            if p.returncode:
                self.flash = clean(f"tmux new-window failed: {(p.stderr.strip().splitlines() or ['?'])[0]}")
            return
        curses.endwin()
        if note:
            print(note, flush=True)
        code, err = run_attached(argv)
        if args[0] == "edit":
            wait_for_enter()
        self.back(code, err, args)

    def compose(self, tid):
        """`m`: write a message in the user's editor and send it with minion send."""
        fd, path = tempfile.mkstemp(prefix=f"minion-msg-{tid}-", suffix=".txt")  # mode 0600
        try:
            with os.fdopen(fd, "w") as f:
                f.write(message_template(tid))
            curses.endwin()
            try:
                code = wait_through_ctrl_c(subprocess.Popen([*editor_command(os.environ), path]))
            except OSError as e:
                code, self.flash = None, clean(f"editor failed: {e}")
            text = Path(path).read_text(errors="replace") if code == 0 else ""
        finally:
            try:
                os.unlink(path)
            except OSError:
                pass
        self.scr.clear()
        self.scr.refresh()
        if code is None:
            return
        msg = message_text(text)
        if msg is None:
            self.flash = "cancelled"
            return
        note = self.note(["send", tid])
        if note:
            self.flash = note
            self.draw()
        try:
            p = subprocess.run(send_argv(tid), input=msg, capture_output=True, text=True, timeout=120,
                               env={**os.environ, "MINION_FROM": "tui"})
            first, second = (p.stdout, p.stderr) if p.returncode == 0 else (p.stderr, p.stdout)
            out = (first.strip() or second.strip()).splitlines()
            last = out[-1] if out else ""
            self.flash = clean(last if p.returncode == 0 else f"send failed ({p.returncode}){': ' + last if last else ''}")
        except (OSError, subprocess.SubprocessError) as e:
            self.flash = clean(f"send failed: {e}")
        self.refresh_data()

    def show_report_link(self, tid):
        url = report_url(os.environ.get("WEB_BASE_URL", ""), tid)
        if url is None:
            self.flash = WEB_BASE_ERROR
            return
        self.show_link(url, "Sign in to Minion in your browser first (w in the TUI).")

    def show_web_sign_in(self):
        base = web_base_url(os.environ.get("WEB_BASE_URL", ""))
        if base is None:
            self.flash = WEB_BASE_ERROR
            return
        error = "Could not get the Minion web sign-in link."
        try:
            code, out, _ = run("web", "--url")
        except (OSError, subprocess.SubprocessError):
            self.flash = error
            return
        # Keep the CLI's sign-in query and use the address reachable by the browser.
        query = out.strip().partition("?")[2]
        if code or not re.fullmatch(r"t=[a-zA-Z0-9]+", query):
            self.flash = error
            return
        self.show_link(f"{base}/?{query}", "Open this link to sign in to the Minion web UI.")

    def show_link(self, url, message):
        # Write directly so the terminal can wrap the full URL and handle OSC 8.
        # Keep the link on the TUI screen so Enter clears it, including for sign-in.
        self.scr.timeout(-1)
        while True:
            self.scr.clear()
            self.scr.refresh()
            print(f"{message}\r\n\r\n\x1b]8;;{url}\x1b\\{url}\x1b]8;;\x1b\\"
                  f"\r\n\r\n{BACK_PROMPT}", end="", flush=True)
            key = self.scr.getch()
            while key not in (10, 13, curses.KEY_ENTER, 27, curses.KEY_RESIZE):
                key = self.scr.getch()
            if key != curses.KEY_RESIZE:
                break
        self.scr.clear()

    def download_report(self, args):
        """`d`: save the report as markdown (report.md) to ~/Downloads."""
        note = self.note(args)
        if note:
            self.flash = note
            self.draw()
        try:
            code, out, err = run(*args, timeout=120)
            last = (err.strip().splitlines() or [""])[-1]
            done = f"saved {(out.strip().splitlines() or ['?'])[-1]}"
            self.flash = clean(done if code == 0
                               else (re.sub(r"^minion: ", "", last) or f"minion {' '.join(args)} failed ({code})"))
        except (OSError, subprocess.SubprocessError) as e:
            self.flash = clean(f"report failed: {e}")

    def back(self, code, err, args):
        """Coming back from a command: redraw (with the data from before at once),
        say if it failed, refresh."""
        self.apply_fetched()  # a refresh that ended while we were away
        self.back_at = (time.monotonic(), args[0])
        self.scr.clear()
        self.scr.refresh()
        if code:
            last = (err.strip().splitlines() or [""])[-1]
            self.flash = clean(f"minion {' '.join(args)} failed ({code}){': ' + last if last else ''}")
        self.refresh_data()
        self.draw()
        tlog(f"back from minion {args[0]}: redrawn", self.back_at[0])

    def loop(self):
        try:
            curses.curs_set(0)
        except curses.error:
            pass
        self.scr.keypad(True)
        # First paint at once, the task list as soon as it can be read without
        # coder ssh, then a full refresh (Coder workers' live state).
        self.refresh_data(cached=True)
        self.again = True
        painted = False
        redraw = True
        while True:
            if self.apply_fetched():
                redraw = True
            if redraw:
                self.draw()
                if not painted:
                    painted = True
                    tlog("first paint", STARTED)
            redraw = True
            # Wake soon while a refresh runs, to show it; otherwise when the next is due.
            self.scr.timeout(100 if self.fetching else max(1, int((self.due - time.monotonic()) * 1000)))
            key = self.scr.getch()
            if key == -1:
                redraw = False
                if not self.fetching and time.monotonic() >= self.due:
                    self.refresh_data()
                continue
            if key == curses.KEY_RESIZE:
                continue
            self.flash = ""
            i = self.index()
            if key in (curses.KEY_UP, ord("k")):
                self.sel = self.rows[max(0, i - 1)]["id"]
            elif key in (curses.KEY_DOWN, ord("j")):
                self.sel = self.rows[min(len(self.rows) - 1, i + 1)]["id"]
            elif key in (ord("q"), ord("Q")):
                return
            elif key == ord("r"):
                self.refresh_data()
            elif key == ord("w"):
                self.show_web_sign_in()
            elif key == ord("m"):
                self.compose((self.selected() or SUPERVISOR)["id"])
            elif key in (10, 13, curses.KEY_ENTER, ord("t"), ord("e"), ord("v"), ord("d"), ord("x")):
                row = self.selected() or SUPERVISOR
                todo = action(row, chr(key) if key in (ord("t"), ord("e"), ord("v"), ord("d"), ord("x")) else "enter")
                if todo is None:
                    continue
                prompt, args = todo
                if args is None:
                    self.flash = clean(prompt)
                    continue
                if prompt and not self.ask(prompt):
                    continue
                if args[0] == "report-link":
                    self.show_report_link(args[1])
                    continue
                if args[0] == "report":
                    self.download_report(args)
                    continue
                if args[0] == "done":
                    self.close_task(args[1])
                    continue
                self.enter_session(args)


def fetch(cached=False):
    """What a refresh reads (in a thread, so no curses here): hosts.conf, `minion
    status --json` (--cached: see refresh_data) and `minion status supervisor`.
    A dict of when it started, hosts_conf, and tasks and supervisor or error."""
    t0 = time.monotonic()
    got = {"started": t0}
    try:
        got["hosts_conf"] = (HOME / "hosts.conf").read_text(errors="replace")
    except OSError:
        got["hosts_conf"] = ""
    try:
        code, out, err = run("status", "--json", *(["--cached"] if cached else []))
        if code:
            raise ValueError(err)
        tasks = json.loads(out or "[]")
        if not isinstance(tasks, list):
            raise ValueError("not a list")
    except (ValueError, OSError, subprocess.SubprocessError) as e:
        got["error"] = (str(e).strip().splitlines() or ["?"])[0]
        return got
    got["tasks"] = [t for t in tasks if isinstance(t, dict)]
    try:
        code, out, _ = run("status", "supervisor")
        got["supervisor"] = parse_record(out) if code == 0 else {}
    except (OSError, subprocess.SubprocessError):
        got["supervisor"] = {}
    tlog(f"refresh{' (cached)' if cached else ''}: 2 minion calls, {len(got['tasks'])} task(s)", t0)
    return got


def wait_through_ctrl_c(p):
    """Wait for a child on this terminal. Ctrl-C goes to it (less uses it to stop
    following), so it must not end the TUI."""
    while True:
        try:
            return p.wait()
        except KeyboardInterrupt:
            continue


def view_output(tail_argv, less_argv):
    """`tail_argv | less_argv` with less on this terminal; returns (exit code, error)
    when the output command fails on its own. The output command runs in its own
    process group with no terminal (so Ctrl-C in less doesn't reach it), and the
    whole group (minion tail, its tail -F, any coder ssh) is stopped when less quits:
    a follow never ends by itself."""
    try:
        tail = subprocess.Popen(tail_argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, start_new_session=True,
                                env={**os.environ, "MINION_FROM": "tui"})
    except OSError as e:
        return 127, str(e)
    try:
        less = subprocess.Popen(less_argv, stdin=tail.stdout)
    except OSError as e:
        stop_group(tail)
        return 127, f"{less_argv[0]}: {e}"
    finally:
        tail.stdout.close()
    wait_through_ctrl_c(less)
    ended = tail.poll()  # the output command ended by itself (an error, or a snapshot)
    t = time.monotonic()
    stop_group(tail)
    tlog("less closed: output command stopped", t)
    if ended and ended > 0 and ended != 128 + signal.SIGPIPE:  # not cut off by less quitting
        return ended, "see its output"
    return 0, ""


def stop_group(p):
    for sig, wait in ((signal.SIGTERM, 2), (signal.SIGKILL, 2)):
        try:
            os.killpg(p.pid, sig)
        except OSError:
            pass
        try:
            p.wait(timeout=wait)
            return
        except subprocess.TimeoutExpired:
            continue


def run_attached(argv):
    """Run a command on this terminal (stdin and stdout stay the tty) and return
    (exit code, its stderr). Stderr is passed through to the screen as it comes and
    kept for the footer. Ctrl-C reaches the command, not the TUI."""
    try:
        p = subprocess.Popen(argv, stderr=subprocess.PIPE, env={**os.environ, "MINION_FROM": "tui"})
    except OSError as e:
        return 127, str(e)
    chunks = []

    def pump():
        for chunk in iter(lambda: os.read(p.stderr.fileno(), 4096), b""):
            chunks.append(chunk)
            try:
                os.write(2, chunk)
            except OSError:
                pass

    th = threading.Thread(target=pump, daemon=True)
    th.start()
    code = wait_through_ctrl_c(p)
    th.join(timeout=2)
    return code, b"".join(chunks).decode(errors="replace")


def main(scr):
    try:
        App(scr).loop()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    if not sys.stdout.isatty():
        sys.exit("minion tui needs a terminal")
    os.environ.setdefault("ESCDELAY", "25")
    curses.wrapper(main)
