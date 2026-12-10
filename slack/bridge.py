#!/usr/bin/env python3
"""minion Slack bridge (optional).

Holds the Socket Mode websocket (so no public URL is needed) and turns the owner's
Slack activity into `minion` CLI calls. All logic stays in bash; this file only
translates events.

  In a DM with the bot, every owner message is handled; anywhere else (channels,
  group DMs, private channels) only messages that @mention the bot are:
  message in a thread bound to a task -> minion send <task> "<text>"   ("sup ..." goes to the supervisor)
                                        a review's "post: ..." answer -> minion decide <task> "<text>" --from slack-dm|slack-thread
                                        (a review's DM thread, where its decisions and results land, counts as bound)
  any other message                   -> minion send supervisor "<channel>:<thread_ts> <text>" (arrives as "slack: ...")
  a review card's Post selected / Post all / Post none -> minion decide <task> "post: 3,6|post: none" --from slack-dm --seq <n>
  a proposed result line's Post to thread / Don't post -> minion slack post-line|skip-line <task>
  "thread: <text>" in a review's DM thread -> minion slack post-line <task> --text "<text>" (also after cleanup)
  Merge button                       -> minion merge <task> --pr <n> --approved "Slack Merge button pressed by <user> ..."
  Hold button                        -> minion send supervisor "..."
  owner reacts :<SLACK_FLAG_EMOJI>: (default :warning:) to a bot message -> minion send supervisor "flagged: <task|task (closed)|->: <channel>:<ts> ..." (once per message)

Only SLACK_OWNER_ID is obeyed. The one exception: in a channel listed in
SLACK_REVIEW_CHANNELS, anyone else's @mention of the bot (outside a worker's thread)
goes to the supervisor as an untrusted "review-request: ..." message, flattened to one
line, with the thread root's text when the mention is a reply. Everything else from
anyone else is ignored.

A watchdog keeps the websocket up: every WATCH_INTERVAL seconds it checks the connection
and reconnects (with backoff) when it dropped, or when the loop ran late because the machine
slept; it records the result in state/slack.health and exits non-zero after GIVE_UP_AFTER
seconds without a connection, so `minion up`'s restart loop starts a fresh bridge.
Env: SLACK_BOT_TOKEN, SLACK_APP_TOKEN, SLACK_OWNER_ID, SLACK_REVIEW_CHANNELS, SLACK_FLAG_EMOJI, MINION_HOME, MINION_ROOT.
"""
import os
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import Callable, Optional

HOME = Path(os.environ.get("MINION_HOME", Path.home() / ".minion"))
ROOT = Path(os.environ.get("MINION_ROOT", Path(__file__).resolve().parent.parent))
MINION = str(ROOT / "bin" / "minion")


def log(msg: str) -> None:
    (HOME / "state").mkdir(parents=True, exist_ok=True)
    with open(HOME / "state" / "slack.log", "a") as f:
        f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S')} {msg}\n")


def minion(*args: str, source: str = "slack") -> tuple[int, str]:
    # MINION_FROM tags supervisor messages: "slack" is the owner; "review-request" is anyone else.
    env = {**os.environ, "MINION_HOME": str(HOME), "MINION_FROM": source}
    p = subprocess.run([MINION, *args], capture_output=True, text=True, env=env)
    out = (p.stdout + p.stderr).strip()
    log(f"minion {args[0]} {args[1] if len(args) > 1 else ''} -> {p.returncode} {out[:200]}")
    return p.returncode, out


def read_meta(path: Path) -> dict:
    """A task record (key=value lines; the last assignment wins, as in lib/common.sh)."""
    return dict(line.split("=", 1) for line in path.read_text().splitlines() if "=" in line)


def owner_dm() -> str:
    """The owner's DM channel with the bot, as written at start (state/slack.dm)."""
    try:
        return (HOME / "state" / "slack.dm").read_text().strip()
    except OSError:
        return ""


def bound_tasks(channel: str, thread_ts: str) -> list:
    """(id, archived) for each task bound to this Slack thread: via `minion slack thread`, or
    a review's DM thread (slack_dm_ts in the owner's DM), where its decisions and results land."""
    found, dm = [], owner_dm()
    for meta in (HOME / "tasks").glob("*/meta"):
        kv = read_meta(meta)
        own = kv.get("slack_channel") == channel and kv.get("slack_ts") == thread_ts
        in_dm = bool(dm) and channel == dm and kv.get("slack_dm_ts") == thread_ts
        if (own or in_dm) and kv.get("id"):
            found.append((kv["id"], kv.get("archived") == "1"))
    return found


def task_kind(task: str) -> str:
    """ship, research or review ("" when unknown)."""
    meta = HOME / "tasks" / task / "meta"
    return read_meta(meta).get("kind", "") if meta.exists() else ""


def task_for_thread(channel: str, thread_ts: str) -> str:
    """The live (not cleaned-up) task bound to this Slack thread, if any. Steering uses this,
    so replies never reach a closed task."""
    return next((t for t, archived in bound_tasks(channel, thread_ts) if not archived), "")


def task_for_flag(channel: str, thread_ts: str) -> str:
    """For a flag: the task bound to this thread, a live one first, else a cleaned-up one
    marked "<id> (closed)", so a flag on a finished task's message still names it."""
    tasks = bound_tasks(channel, thread_ts)
    live = [t for t, archived in tasks if not archived]
    if live:
        return live[0]
    return f"{tasks[0][0]} (closed)" if tasks else ""


def route(event: dict, me: str, owner: str, task_for: Callable[[str, str], str]) -> Optional[tuple[str, str]]:
    """Decide what an Events API event means: (recipient, message) for `minion send`, or None to ignore it.

    In a DM with the bot (channel_type im) every owner message counts. Anywhere else only an
    @mention of the bot does: a mention there arrives as both an app_mention and a message
    event, so only the app_mention is acted on, and a plain reply (even in a bound thread) is
    ignored.
    """
    if event.get("bot_id") or event.get("subtype") or event.get("user") != owner:
        return None
    etype, raw = event.get("type"), event.get("text") or ""
    if event.get("channel_type") == "im":
        if etype != "message":
            return None
    elif etype != "app_mention" or f"<@{me}>" not in raw:
        return None
    channel, ts = event.get("channel", ""), event.get("ts", "")
    thread_ts = event.get("thread_ts") or ""
    text = raw.replace(f"<@{me}>", "").strip()
    if not text:
        return None
    # 1. Messages in a worker's thread steer that worker ("sup ..." reaches the supervisor).
    task = task_for(channel, thread_ts) if thread_ts else ""
    if task:
        if text.lower().startswith("sup "):
            return "supervisor", f"{channel}:{thread_ts} (in {task}'s thread) {text[4:].strip()}"
        return task, text
    # 2. Everything else goes to the supervisor.
    return "supervisor", f"{channel}:{thread_ts or ts} {text}"


def is_post_answer(text: str) -> bool:
    return text.strip().lower().startswith("post:")


def command(r: tuple, channel_type: str, kind_of: Callable[[str], str] = task_kind) -> list:
    """The `minion` argv for a routed message. A review's "post: ..." answer goes through
    `minion decide`, so it counts only if nobody answered first (from the DM, the shared
    thread or the supervisor's chat); everything else is `minion send`."""
    to, text = r
    if to != "supervisor" and is_post_answer(text) and kind_of(to) == "review":
        source = "slack-dm" if channel_type == "im" else "slack-thread"
        return ["decide", to, text.strip(), "--from", source]
    return ["send", to, text]


POST_BUTTONS = {"minion_post_selected", "minion_post_all", "minion_post_none"}


def picked(payload: dict) -> list:
    """The finding numbers ticked on a review card (its minion_pick checkboxes), in order."""
    nums = set()
    for block in ((payload.get("state") or {}).get("values") or {}).values():
        for action_id, value in block.items():
            if action_id == "minion_pick":
                nums.update(o.get("value", "") for o in value.get("selected_options") or [])
    return sorted((n for n in nums if n.isdigit()), key=int)


def post_action(payload: dict, owner: str) -> Optional[tuple]:
    """A press of a review card's post button: (argv for `minion decide`, None), or (None, a note
    for the owner) when nothing can be sent, or None when this is not such a press (or not the owner's).

    The button value is "<task>:<seq>" ("<task>:<seq>:<numbers>" for Post all), so a press on an
    older card than the review's latest question is refused by `minion decide --seq` as out of date.
    """
    if (payload.get("user") or {}).get("id") != owner:
        return None
    for a in payload.get("actions") or []:
        aid = a.get("action_id")
        if aid not in POST_BUTTONS:
            continue
        task, _, rest = (a.get("value") or "").partition(":")
        seq, _, everything = rest.partition(":")
        if not task or not seq.isdigit():
            return None
        if aid == "minion_post_none":
            answer, words = "post: none", "Post none"
        elif aid == "minion_post_all":
            nums = [n for n in everything.split(",") if n.isdigit()]
            if not nums:
                return None, "Nothing to post."
            answer, words = "post: " + ",".join(nums), "Post all: " + ", ".join("#" + n for n in nums)
        else:
            nums = picked(payload)
            if not nums:
                return None, "Tick at least one finding, or press Post none."
            answer, words = "post: " + ",".join(nums), "Post selected: " + ", ".join("#" + n for n in nums)
        return ["decide", task, answer, "--from", "slack-dm", "--seq", seq, "--words", words], None
    return None


LINE_BUTTONS = {"minion_line_post": "post-line", "minion_line_skip": "skip-line"}


def line_action(payload: dict, owner: str) -> Optional[list]:
    """A press of Post to thread / Don't post on a proposed result line: the `minion slack` argv, or None."""
    if (payload.get("user") or {}).get("id") != owner:
        return None
    for a in payload.get("actions") or []:
        sub, task = LINE_BUTTONS.get(a.get("action_id", "")), a.get("value") or ""
        if sub and re.fullmatch(r"[a-z0-9][a-z0-9-]*", task):
            return ["slack", sub, task]
    return None


def line_reply(event: dict, owner: str, bound: Callable[[str, str], list],
               kind_of: Callable[[str], str] = task_kind) -> Optional[list]:
    """The owner's "thread: <text>" reply in a review's DM thread: post that text as the result line
    in its shared thread (`minion slack post-line <task> --text`). bound is bound_tasks: a cleaned-up
    review counts too, since the line is often approved after the review is closed."""
    if event.get("bot_id") or event.get("subtype") or event.get("user") != owner:
        return None
    if event.get("type") != "message" or event.get("channel_type") != "im" or not event.get("thread_ts"):
        return None
    m = re.match(r"\s*thread:\s*(.+)", event.get("text") or "", re.I | re.S)
    if not m:
        return None
    tasks = bound(event.get("channel", ""), event["thread_ts"])
    live = [t for t, archived in tasks if not archived]
    task = live[0] if live else (tasks[0][0] if tasks else "")
    if not task or kind_of(task) != "review":
        return None
    return ["slack", "post-line", task, "--text", " ".join(m.group(1).split())]


def respond(response_url: str, text: str) -> None:
    """A note only the owner sees, under the message they pressed (the action's response_url)."""
    if not response_url.startswith("https://hooks.slack.com/"):
        return
    import json
    import urllib.request
    body = json.dumps({"response_type": "ephemeral", "replace_original": False, "text": text}).encode()
    req = urllib.request.Request(response_url, data=body, headers={"Content-Type": "application/json"})
    try:
        urllib.request.urlopen(req, timeout=10).close()
    except Exception as exc:
        log(f"response_url failed: {exc!r}")


DEFAULT_FLAG_EMOJI = "warning"


def flag_emoji(value: Optional[str]) -> str:
    """SLACK_FLAG_EMOJI as Slack names it in reaction events: no colons or spaces; empty = the default."""
    name = (value or "").strip().strip(":").strip()
    return name or DEFAULT_FLAG_EMOJI


FLAG_REACTION = flag_emoji(os.environ.get("SLACK_FLAG_EMOJI"))
FLAG_TEXT_MAX = 2000


def flag(event: dict, me: str, bot_id: str, owner: str,
         fetch: Callable[[str, str], Optional[dict]], task_for: Callable[[str, str], str],
         seen: Path, reaction: Optional[str] = None) -> Optional[str]:
    """The supervisor message for the owner's flag reaction on one of the bot's messages, or None.

    The flag reaction is `reaction`, else FLAG_REACTION (SLACK_FLAG_EMOJI, default :warning:).

    fetch(channel, ts) returns that message (or None); task_for is task_for_flag. The task is the one
    bound to the message's thread, or to the message itself when it is a thread root, "<id> (closed)"
    when that task was cleaned up. Each message is
    flagged once: its <channel>:<ts> is recorded in `seen`, so removing and re-adding the reaction does
    nothing.
    """
    reaction = reaction or FLAG_REACTION
    item = event.get("item") or {}
    if (event.get("type") != "reaction_added" or event.get("reaction") != reaction
            or event.get("user") != owner or item.get("type") != "message"):
        return None
    if event.get("item_user") not in (None, "", me):
        return None
    channel, ts = item.get("channel", ""), item.get("ts", "")
    if not channel or not ts:
        return None
    key = f"{channel}:{ts}"
    if seen.exists() and key in seen.read_text().split():
        return None
    msg = fetch(channel, ts)
    if not msg or not (msg.get("user") == me or (bot_id and msg.get("bot_id") == bot_id)):
        return None
    seen.parent.mkdir(parents=True, exist_ok=True)
    with open(seen, "a") as f:
        f.write(key + "\n")
    task = task_for(channel, msg.get("thread_ts") or ts) or "-"
    text = (msg.get("text") or "").strip() or "(no text)"
    if len(text) > FLAG_TEXT_MAX:
        text = text[:FLAG_TEXT_MAX] + " [...]"
    return f'flagged: {task}: {key} the user reacted :{reaction}: (unhelpful or misleading) to: "{text}"'


REVIEW_TEXT_MAX = 1000


def one_line(text: str) -> str:
    """Untrusted text as one bounded line, so it can't pose as a separate inbox message."""
    text = " ".join(text.split())
    return text if len(text) <= REVIEW_TEXT_MAX else text[:REVIEW_TEXT_MAX] + "…"


def review_request(event: dict, me: str, owner: str, channels: set, task_for: Callable[[str, str], str],
                   root_text: Callable[[str, str], str]) -> Optional[str]:
    """A non-owner's @mention of the bot in a review channel: the supervisor message, or None.

    Only an app_mention counts (so it is handled once), only in a channel listed in
    SLACK_REVIEW_CHANNELS, never from the owner (route() handles the owner), a bot or the
    bot itself, and never in a thread bound to a worker. The text is data for the supervisor,
    sent under its own tag; when the mention is a reply, the thread root's text is added so a
    PR link posted there is visible.
    """
    user, channel = event.get("user") or "", event.get("channel", "")
    if not channels or channel not in channels or event.get("type") != "app_mention":
        return None
    if event.get("bot_id") or event.get("subtype") or not user or user in (owner, me):
        return None
    raw = event.get("text") or ""
    if f"<@{me}>" not in raw:
        return None
    ts, thread_ts = event.get("ts", ""), event.get("thread_ts") or ""
    if thread_ts and task_for(channel, thread_ts):
        return None
    text = one_line(raw.replace(f"<@{me}>", ""))
    root = one_line(root_text(channel, thread_ts)) if thread_ts and thread_ts != ts else ""
    if not text and not root:
        return None
    msg = f"{channel}:{thread_ts or ts} from <@{user}>: {text or '(no text)'}"
    return msg + (f" [thread root: {root}]" if root else "")


def parse_channels(value: str) -> list:
    """SLACK_REVIEW_CHANNELS: channel ids or names (#code-reviews), comma or space separated."""
    return [c.lstrip("#") for c in re.split(r"[\s,]+", value) if c.lstrip("#")]


def is_channel_id(c: str) -> bool:
    return re.fullmatch(r"[CG][A-Z0-9]{6,}", c) is not None


HEALTH_FILE = HOME / "state" / "slack.health"
WATCH_INTERVAL = 30          # seconds between connection checks
WAKE_GAP = 60                # a check this late means the machine slept: reconnect even if the socket looks open
GIVE_UP_AFTER = 300          # disconnected this long despite retries: exit so the session restarts the bridge
BACKOFF = (5, 10, 20, 40, 60)  # seconds between reconnect attempts


def write_health(path: Path, **values) -> None:
    """Merge key=value pairs into the health file (state, checked, last_connected, last_disconnect, ...),
    written whole so readers never see half a file."""
    kv = {}
    if path.exists():
        kv = dict(line.split("=", 1) for line in path.read_text().splitlines() if "=" in line)
    kv.update({k: str(v) for k, v in values.items()})
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text("".join(f"{k}={v}\n" for k, v in kv.items()))
    tmp.replace(path)


class Watchdog:
    """Keeps a Socket Mode client connected. tick() runs one check and returns the seconds to
    wait before the next, or None to give up; run() loops until then and returns the exit code.

    client needs is_connected() and connect_to_new_endpoint(force=True) (slack_sdk's
    SocketModeClient); now, sleep and say (the log) are injectable for tests.
    """

    def __init__(self, client, health: Path = HEALTH_FILE, now: Callable[[], float] = time.time,
                 sleep: Callable[[float], None] = time.sleep, say: Callable[[str], None] = log,
                 interval: float = WATCH_INTERVAL, wake_gap: float = WAKE_GAP,
                 give_up: float = GIVE_UP_AFTER, backoff: tuple = BACKOFF):
        self.client, self.health, self.now, self.sleep, self.say = client, health, now, sleep, say
        self.interval, self.wake_gap, self.give_up, self.backoff = interval, wake_gap, give_up, backoff
        self.due: Optional[float] = None       # when the next tick should run
        self.down_since: Optional[float] = None
        self.attempts = 0

    def connected(self) -> bool:
        try:
            return bool(self.client.is_connected())
        except Exception:
            return False

    def reconnect(self) -> bool:
        self.attempts += 1
        try:
            self.client.connect_to_new_endpoint(force=True)
        except Exception as exc:
            self.say(f"slack: reconnect attempt {self.attempts} failed: {exc!r}")
            return False
        return self.connected()

    def started(self) -> None:
        """The first connection is up."""
        t = self.now()
        write_health(self.health, state="connected", pid=os.getpid(), checked=int(t), last_connected=int(t))
        self.due = t + self.interval

    def tick(self) -> Optional[float]:
        t = self.now()
        late = 0.0 if self.due is None else t - self.due
        up = self.connected()
        if not up and self.down_since is None:
            self.down_since = t
            self.say("slack: connection lost; reconnecting")
            write_health(self.health, state="disconnected", checked=int(t), last_disconnect=int(t))
        if up and late > self.wake_gap:
            # After sleep the old socket can look open but be dead: replace it.
            self.say(f"slack: watchdog ran {late:.0f}s late (machine asleep?); reconnecting")
            up = self.reconnect()
            if not up and self.down_since is None:
                self.down_since = t
                write_health(self.health, state="disconnected", checked=int(t), last_disconnect=int(t))
        elif not up:
            up = self.reconnect()
        if up:
            if self.down_since is not None or self.attempts:
                gone = f" after {t - self.down_since:.0f}s" if self.down_since is not None else ""
                self.say(f"slack: reconnected{gone}")
                write_health(self.health, state="connected", last_connected=int(t))
            self.down_since, self.attempts = None, 0
            write_health(self.health, checked=int(t))
            return self._next(t, self.interval)
        if t - self.down_since >= self.give_up:
            self.say(f"slack: still disconnected after {t - self.down_since:.0f}s and {self.attempts} attempts; "
                     "exiting so the bridge restarts")
            write_health(self.health, state="down", checked=int(t))
            return None
        write_health(self.health, state="disconnected", checked=int(t))
        return self._next(t, self.backoff[min(self.attempts, len(self.backoff)) - 1])

    def _next(self, t: float, delay: float) -> float:
        self.due = t + delay
        return delay

    def run(self) -> int:
        while True:
            delay = self.tick()
            if delay is None:
                return 1
            self.sleep(delay)


def main() -> int:
    from slack_sdk import WebClient
    from slack_sdk.socket_mode import SocketModeClient
    from slack_sdk.socket_mode.request import SocketModeRequest
    from slack_sdk.socket_mode.response import SocketModeResponse

    OWNER = os.environ["SLACK_OWNER_ID"]
    write_health(HEALTH_FILE, state="starting", pid=os.getpid(), checked=int(time.time()))
    web = WebClient(token=os.environ["SLACK_BOT_TOKEN"])
    auth = web.auth_test()
    me, bot_id = auth["user_id"], auth.get("bot_id") or ""
    dm = web.conversations_open(users=OWNER)["channel"]["id"]
    (HOME / "state").mkdir(parents=True, exist_ok=True)
    (HOME / "state" / "slack.dm").write_text(dm + "\n")
    log(f"bridge up as {me}; owner DM {dm}")

    # Review channels: ids as given; names resolved once here (needs channels:read, groups:read for private).
    wanted = parse_channels(os.environ.get("SLACK_REVIEW_CHANNELS", ""))
    review = {c for c in wanted if is_channel_id(c)}
    names = {c for c in wanted if not is_channel_id(c)}
    if names:
        try:
            cursor = None
            while True:
                page = web.conversations_list(types="public_channel,private_channel", exclude_archived=True,
                                              limit=1000, cursor=cursor)
                for ch in page.get("channels", []):
                    if ch.get("name") in names:
                        review.add(ch["id"])
                        names.discard(ch["name"])
                cursor = (page.get("response_metadata") or {}).get("next_cursor")
                if not cursor or not names:
                    break
        except Exception as exc:
            log(f"could not look up review channel names ({exc!r}); use channel ids in SLACK_REVIEW_CHANNELS")
        if names:
            log(f"review channels not found: {', '.join(sorted(names))}")
    if review:
        log(f"review requests accepted from anyone in: {', '.join(sorted(review))}")

    def ack_eyes(channel: str, ts: str) -> None:
        try:
            web.reactions_add(channel=channel, timestamp=ts, name="eyes")
        except Exception:
            pass

    def fetch_message(channel: str, ts: str) -> Optional[dict]:
        # replies finds a message by ts whether it is a thread root, a reply or a lone message.
        try:
            for m in web.conversations_replies(channel=channel, ts=ts, limit=200).get("messages", []):
                if m.get("ts") == ts:
                    return m
        except Exception as exc:
            log(f"conversations.replies failed: {exc!r}")
        try:
            for m in web.conversations_history(channel=channel, latest=ts, oldest=ts, inclusive=True, limit=1).get("messages", []):
                if m.get("ts") == ts:
                    return m
        except Exception as exc:
            log(f"conversations.history failed: {exc!r}")
        return None

    def root_text(channel: str, thread_ts: str) -> str:
        return (fetch_message(channel, thread_ts) or {}).get("text") or ""

    def on_event(event: dict) -> None:
        if event.get("type") == "reaction_added":
            # No acknowledgement in Slack: the flag is discussed in the supervisor's terminal.
            msg = flag(event, me, bot_id, OWNER, fetch_message, task_for_flag, HOME / "state" / "slack.flagged")
            if msg:
                minion("send", "supervisor", msg)
            return
        lr = line_reply(event, OWNER, bound_tasks)
        if lr:
            rc, out = minion(*lr, source="slack-dm")
            if rc == 0:
                ack_eyes(event.get("channel", ""), event.get("ts", ""))
            else:
                try:
                    web.chat_postMessage(channel=event.get("channel", ""), thread_ts=event.get("thread_ts"),
                                         text="Not posted: " + (out.replace("minion: ", "").strip() or "it failed"))
                except Exception as exc:
                    log(f"chat.postMessage failed: {exc!r}")
            return
        r = route(event, me, OWNER, task_for_thread)
        if r:
            argv = command(r, event.get("channel_type", ""))
            rc, out = minion(*argv)
            if argv[0] == "decide" and rc != 0:
                # Already answered (exit 3) or no longer asking: say so where the answer was given.
                why = out.replace("minion: ", "").strip() or "it was not recorded"
                where = {"channel": event.get("channel", ""), "text": f"Not sent: {why}",
                         "thread_ts": event.get("thread_ts") or event.get("ts", "")}
                try:
                    if event.get("channel_type") == "im":
                        web.chat_postMessage(**where)
                    else:   # a shared thread: only the owner sees it
                        web.chat_postEphemeral(user=OWNER, **where)
                except Exception as exc:
                    log(f"chat.postMessage failed: {exc!r}")
                return
            ack_eyes(event.get("channel", ""), event.get("ts", ""))
            return
        rr = review_request(event, me, OWNER, review, task_for_thread, root_text)
        if rr:
            minion("send", "supervisor", rr, source="review-request")
            ack_eyes(event.get("channel", ""), event.get("ts", ""))

    def on_action(payload: dict) -> None:
        user = payload.get("user", {}).get("id")
        if user != OWNER:
            return
        line = line_action(payload, OWNER)
        if line:
            # On success minion edits the proposal itself (buttons gone, what happened shown).
            rc, out = minion(*line, source="slack-dm")
            if rc != 0:
                respond(payload.get("response_url", ""), "Not done: " + (out.replace("minion: ", "").strip() or "it failed"))
            return
        post = post_action(payload, OWNER)
        if post:
            argv, note = post
            if argv:
                # On success minion decide edits the card itself (buttons gone, the answer shown).
                rc, out = minion(*argv)
                if rc != 0:
                    note = "Not sent: " + (out.replace("minion: ", "").strip() or "it was not recorded")
            if note:
                respond(payload.get("response_url", ""), note)
            return
        channel = payload.get("channel", {}).get("id", "")
        msg_ts = payload.get("message", {}).get("ts", "")
        for action in payload.get("actions", []):
            # value is "<task>:<pr number>"; buttons from before per-PR merging carry only the task.
            task, _, num = action.get("value", "").partition(":")
            what = f"{task} PR {num}" if num else task
            pr_args = ["--pr", num] if num else []
            if action.get("action_id") == "minion_merge":
                rc, out = minion("merge", task, *pr_args, "--approved", f"Slack Merge button pressed by <@{user}> for {what}")
                result = f"Merge requested for *{what}*." if rc == 0 else f"Merge of *{what}* failed: {out[-300:]}"
                minion("send", "supervisor", f"the user pressed Merge for {what}. Result: {out[-300:]}")
            elif action.get("action_id") == "minion_hold":
                result = f"Holding *{what}*."
                minion("send", "supervisor", f"the user pressed Hold for {what}; do not merge it.")
            else:
                continue
            try:
                web.chat_update(channel=channel, ts=msg_ts, text=result, blocks=[])
            except Exception as exc:
                log(f"chat.update failed: {exc!r}")

    def handle(client: SocketModeClient, req: SocketModeRequest) -> None:
        client.send_socket_mode_response(SocketModeResponse(envelope_id=req.envelope_id))
        try:
            if req.type == "events_api":
                on_event(req.payload.get("event", {}))
            elif req.type == "interactive" and req.payload.get("type") == "block_actions":
                on_action(req.payload)
        except Exception as exc:
            log(f"handler error: {exc!r}")

    client = SocketModeClient(app_token=os.environ["SLACK_APP_TOKEN"], web_client=web)
    client.socket_mode_request_listeners.append(handle)
    client.connect()
    watchdog = Watchdog(client)
    watchdog.started()
    return watchdog.run()


if __name__ == "__main__":
    sys.exit(main())
