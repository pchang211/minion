#!/usr/bin/env python3
"""minion Slack bridge (optional).

Holds the Socket Mode websocket (so no public URL is needed) and turns the owner's
Slack activity into `minion` CLI calls. All logic stays in bash; this file only
translates events.

  In a DM with the bot, every owner message is handled; anywhere else (channels,
  group DMs, private channels) only messages that @mention the bot are:
  message in a thread bound to a task -> minion send <task> "<text>"   ("sup ..." goes to the supervisor)
  any other message                   -> minion send supervisor "<channel>:<thread_ts> <text>" (arrives as "slack: ...")
  Merge button                       -> minion merge <task> --pr <n> --approved "Slack Merge button pressed by <user> ..."
  Hold button                        -> minion send supervisor "..."
  owner reacts :<SLACK_FLAG_EMOJI>: (default :warning:) to a bot message -> minion send supervisor "flagged: <task|task (closed)|->: <channel>:<ts> ..." (once per message)

Only SLACK_OWNER_ID is obeyed. The one exception: in a channel listed in
SLACK_REVIEW_CHANNELS, anyone else's @mention of the bot (outside a worker's thread)
goes to the supervisor as an untrusted "review-request: ..." message, flattened to one
line, with the thread root's text when the mention is a reply. Everything else from
anyone else is ignored.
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


def bound_tasks(channel: str, thread_ts: str) -> list:
    """(id, archived) for each task bound to this Slack thread via `minion slack thread`."""
    found = []
    for meta in (HOME / "tasks").glob("*/meta"):
        kv = dict(line.split("=", 1) for line in meta.read_text().splitlines() if "=" in line)
        if kv.get("slack_channel") == channel and kv.get("slack_ts") == thread_ts and kv.get("id"):
            found.append((kv["id"], kv.get("archived") == "1"))
    return found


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


def main() -> int:
    from slack_sdk import WebClient
    from slack_sdk.socket_mode import SocketModeClient
    from slack_sdk.socket_mode.request import SocketModeRequest
    from slack_sdk.socket_mode.response import SocketModeResponse

    OWNER = os.environ["SLACK_OWNER_ID"]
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
        r = route(event, me, OWNER, task_for_thread)
        if r:
            minion("send", *r)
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
    while True:
        time.sleep(3600)


if __name__ == "__main__":
    sys.exit(main())
