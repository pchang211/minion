import os
from pathlib import Path
import sys
import unicodedata

ROOT = Path(__file__).resolve().parents[2]
os.environ["MINION_BIN"] = str(ROOT / "bin/minion")
os.environ["WEB_TOKEN_FILE"] = os.devnull
sys.path[:0] = [str(ROOT / "tui"), str(ROOT / "web")]

import server
import tui

failures = []

def t(name, ok):
    if not ok:
        failures.append(name)
    print(("ok   " if ok else "FAIL ") + name)

sample = [{"id": "a1", "state": "working", "mode": "headless"}, {"id": "b2", "state": "ready", "mode": "interactive"},
          {"id": "-x", "state": "working"}, {"id": "c3", "state": "done"}]
rows = tui.build_rows(sample)
t("tui rows: supervisor first, then tasks with usable ids", [r["id"] for r in rows] == ["supervisor", "a1", "b2", "c3"])
t("tui counts live tasks like the web page", tui.live_count(sample) == 3)
t("tui shows a finished research task as report ready, kept open, in the success colour",
  tui.shown_state({"kind": "research", "state": "done"}) == "report ready" and tui.state_tone("report ready") == "good"
  and ("State:", None, "report ready (finished; open until you close it with x)") in tui.fact_lines({"kind": "research", "state": "done"}, "local"))
t("tui keeps other states as they are: a ship's done, a working or closed research task",
  (tui.shown_state({"kind": "ship", "state": "done"}), tui.shown_state({"kind": "research", "state": "working"}), tui.shown_state({"kind": "research", "state": "done", "archived": "1"}), tui.shown_state({"kind": "review", "state": "done"})) == ("done", "working", "done", "done")
  and ("State:", None, "?") in tui.fact_lines({}, "local"))
t("tui colours states like the web page", (tui.state_tone("blocked"), tui.state_tone("merged"), tui.state_tone("pr"), tui.state_tone("working")) == ("bad", "good", "warn", None))
t("tui shows control characters as ?", tui.clean("a\x1b[31mb\x07\tc\x7f") == "a?[31mb?\tc?")
t("tui status lines get local times and are cleaned", tui.status_lines("1765000000 working: \x1b]0;x\x07go")[0].endswith(" working: ?]0;x?go"))
t("tui Enter on the supervisor attaches to it", tui.action(rows[0], "enter") == (None, ["attach", "supervisor"]))
t("tui t on the supervisor does nothing", tui.action(rows[0], "t") is None)
t("tui Enter on a worker shows its output", tui.action(rows[1], "enter") == (None, ["tail", "a1", "--all"]))
t("tui output goes to less, at the end and following", tui.view_command(["tail", "a1", "--all"], "/m") == (["/m", "tail", "a1", "--all"], ["less", "-R", "+F", "-Psa1 · F follow · Ctrl-C stop following · q back"]))
tv, _ = tui.view_command(["tail", "a1", "--all"], "/m", "Connecting to x")
t("tui the connecting line is less's first line", tv[:2] == ["sh", "-c"] and tv[3:] == ["sh", "Connecting to x", "/m", "tail", "a1", "--all"])
p, a = tui.action(rows[1], "t")
t("tui t on a headless task asks first", a == ["take", "a1"] and p.startswith("Take over a1? Minion pauses its messages") and p.endswith("[y/N]"))
t("tui t on an interactive task takes without asking", tui.action(rows[2], "t") == (None, ["take", "b2"]))
p, a = tui.action(rows[1], "e")
t("tui e on a headless task asks, then edits", a == ["edit", "a1"] and p.startswith("Edit a1's worktree? It goes on hold") and p.endswith("[y/N]"))
t("tui e refuses the supervisor, interactive tasks and reviews", tui.action(rows[0], "e") == ("the supervisor has no worktree to edit", None)
  and tui.action(rows[2], "e") == ("b2 runs interactively; talk to it with: minion attach b2 --write", None)
  and tui.action({"id": "r1", "kind": "review", "mode": "headless"}, "e") == ("review tasks keep the PR head read-only; nothing to edit", None))
t("tui v on a research task shows its report link", tui.action({"id": "s9", "kind": "research"}, "v") == (None, ["report-link", "s9"]))
t("tui report links use the browser base URL with or without a trailing slash",
  tui.report_url("http://127.0.0.1:9876", "s9") == "http://127.0.0.1:9876/report/s9"
  and tui.report_url("https://minion.example.test/", "s9") == "https://minion.example.test/report/s9")
t("tui report links reject sign-in details, invalid addresses, and terminal controls",
  all(tui.report_url(base, "s9") is None for base in ("", "https://", "javascript:alert(1)", "https://local:bad",
      "https://local/?t=secret", "https://user:secret@local", "https://local/#secret", "https://local/\x1b\\"))
  and tui.report_url("https://local", "s9?t=secret") is None)
t("tui d on a research or review task saves its markdown report", tui.action({"id": "s9", "kind": "research"}, "d") == (None, ["report", "s9", "--save"])
  and tui.action({"id": "r1", "kind": "review"}, "d") == (None, ["report", "r1", "--save"]))
t("tui v: only research tasks have a report page", all(tui.action(r, "v") == ("only research tasks have a report page", None)
  for r in (rows[0], {"id": "x1", "kind": "ship"}, {"id": "r1", "kind": "review"})))
t("tui d: only research and review tasks have a report", all(tui.action(r, "d") == ("only research and review tasks have a report", None)
  for r in (rows[0], {"id": "x1", "kind": "ship"})))
t("tui facts: a research task says v shows its report link and d downloads the markdown, a review only d",
  ("Report:", None, "v show link · d download (markdown)") in tui.fact_lines({"kind": "research"}, "local")
  and ("Report:", None, "d download (markdown)") in tui.fact_lines({"kind": "review"}, "local")
  and not any(l == "Report:" for l, _, _ in tui.fact_lines({"kind": "ship"}, "local")))
t("tui key hints list w, v and d", "w web UI" in tui.KEYS and "v report" in tui.KEYS and "d download" in tui.KEYS)
t("tui mode shows an edit hold", tui.mode_text({"mode": "headless"}, "editing") == "headless (on hold: minion edit)")
t("tui outside tmux runs the command on the terminal", tui.session_command(["attach", "a1"], False, "/m", "/h") == ["/m", "attach", "a1"])
t("tui inside tmux opens a new window, quoted", tui.session_command(["attach", "a1"], True, "/my m", "/h") == ["tmux", "new-window", "-n", "a1", "env -u TMUX MINION_HOME=/h '/my m' attach a1"])
t("tui inside tmux an edit window waits for Enter before it closes", tui.session_command(["edit", "a1"], True, "/m", "/h")[-1] == "env -u TMUX MINION_HOME=/h /m edit a1; printf '\\n%s' 'Press Enter to go back to minion tui.'; read _")
t("tui inside tmux the new window prints the connecting line first", tui.session_command(["take", "a1"], True, "/m", "/h", "Connecting to x")[-1] == "printf '%s\\n' 'Connecting to x'; env -u TMUX MINION_HOME=/h /m take a1")
t("tui timing log: off by default, a path as given, else state/tui-timing.log", (tui.timing_file("", tui.Path("/h")), tui.timing_file("0", tui.Path("/h")), tui.timing_file("/x/t.log", tui.Path("/h")), tui.timing_file("1", tui.Path("/h"))) == (None, None, tui.Path("/x/t.log"), tui.Path("/h/state/tui-timing.log")))
conf = "# <name> coder:<workspace>\nbox coder:ws1\nodd ssh:x\n"
t("tui reads transports like host_transport", [tui.host_transport(h, conf) for h in ("local", "box", "odd", "none")] == ["local", "coder:ws1", None, None])
t("tui emoji: 💻 local, ☁️ Coder, letters without UTF-8", (tui.icon("local", True), tui.icon("remote", True), tui.icon("remote", False), tui.icon("unknown", True)) == ("💻", "☁️", "R", "?"))
t("tui draws emoji only on UTF-8 terminals unless turned off", (tui.emoji_ok({}, "UTF-8"), tui.emoji_ok({"MINION_TUI_EMOJI": "0"}, "UTF-8"), tui.emoji_ok({}, "US-ASCII")) == (True, False, False))
t("tui connecting line for Coder workers only", tui.connecting_line("box", "coder:ws1", True) == "Connecting to ☁️ box (Coder workspace ws1)…" and tui.connecting_line("local", "local", True) is None)
ship = {"kind": "ship", "project": "p", "host": "box", "agent": "claude", "model": "opus", "branch": "minion/a1", "mode": "headless", "state": "pr",
        "prs": [{"url": "u1", "state": "OPEN"}, {"url": "u2", "state": "MERGED"}]}
t("tui facts: labelled, one per line", tui.fact_lines(ship, "coder:ws1") == [
    ("Runs on:", "remote", "box (Coder workspace ws1)"), ("Type:", "ship", "ship (code change → PR)"), ("Project:", None, "p"),
    ("Agent:", None, "claude · model: opus"), ("PR:", None, "u1 (OPEN)"), ("", None, "u2 (MERGED)"), ("Branch:", None, "minion/a1"),
    ("Mode:", None, "headless"), ("State:", None, "pr")])
rv = {l: (w, x) for l, w, x in tui.fact_lines({"kind": "review", "host": "local", "review_pr": "u9", "mode": "headless"}, "local", "interactive")}
t("tui facts: a review shows the PR it reviews, a local worker, taken over", rv["Runs on:"] == ("local", "local (this machine)") and rv["Type:"][1] == "review (reviews a PR)" and rv["Reviews:"][1] == "u9" and "PR:" not in rv and rv["Mode:"][1].startswith("taken over · end it: /exit or Ctrl-D"))
t("tui take state comes from status --json, for any host", [tui.take_turn({"take": k}) for k in ("live", "pending", "editing", "", None)] == ["interactive", "pending", "editing", "", ""])
t("tui mode of a taken-over worker counts its waiting messages and says how to end it",
  tui.mode_text({"id": "h9", "mode": "headless", "queued": 2}, "interactive") == "taken over · 2 messages waiting · end it: /exit or Ctrl-D in its session, or minion release h9"
  and tui.mode_text({"mode": "headless", "queued": 0}, "") == "headless" and tui.mode_text({"mode": "interactive", "queued": 1}) == "interactive · 1 message waiting")
t("tui take marker: TAKEN (loud) with the waiting count; pending and edit hold quiet; none otherwise",
  tui.take_tag({"mode": "headless", "take": "live", "queued": 3}) == ("TAKEN +3", True)
  and tui.take_tag({"mode": "headless", "take": "live", "queued": 1}, long=True) == ("TAKEN OVER · 1 message waiting", True)
  and tui.take_tag({"mode": "headless", "take": "pending", "queued": 2}) == ("taking", False)
  and tui.take_tag({"mode": "headless", "take": "editing", "queued": 0}, long=True) == ("ON HOLD: EDIT", False)
  and tui.take_tag({"mode": "headless", "take": ""}) is None and tui.take_tag({"mode": "interactive", "take": "live"}) is None)
t("tui t goes straight back into a worker already taken over", tui.action({"id": "h9", "mode": "headless", "take": "live"}, "t") == (None, ["take", "h9"])
  and tui.action({"id": "h9", "mode": "headless", "take": ""}, "t")[0].startswith("Take over h9?"))
t("tui facts: unknown hosts and interactive workers", tui.fact_lines({"kind": "research", "host": "gone", "mode": "interactive"}, None)[0] == ("Runs on:", "unknown", "gone (not in hosts.conf)") and ("Mode:", None, "interactive") in tui.fact_lines({"mode": "interactive"}, "local"))
t("tui kind badges: 🚢 ship, 🔬 research, 👀 review, two cells each; letters without emoji", [tui.icon(k, True) for k in ("ship", "research", "review")] == ["🚢", "🔬", "👀"]
  and all(unicodedata.east_asian_width(m) == "W" and len(m) == 1 for m in tui.KIND_ICONS.values())
  and [tui.icon(k, False) for k in ("ship", "research", "review")] == ["sh", "rs", "rv"])
t("tui kind badges differ from each other and from the place icons", len(set(tui.ICONS.values())) == len(tui.ICONS) and len(set(tui.PLAIN_ICONS.values())) == len(tui.PLAIN_ICONS))
t("tui facts: the type line carries the kind's badge and says what it produces", [next(f for f in tui.fact_lines({"kind": k}, "local") if f[0] == "Type:") for k in ("ship", "research", "review")]
  == [("Type:", "ship", "ship (code change → PR)"), ("Type:", "research", "research (investigation → report)"), ("Type:", "review", "review (reviews a PR)")])
t("tui facts: an unknown kind gets no badge", ("Type:", None, "odd") in tui.fact_lines({"kind": "odd"}, "local") and ("Type:", None, "?") in tui.fact_lines({}, "local"))
t("tui agent line: where the agent and model came from", tui.agent_text({"agent": "claude", "model": "opus", "agent_from": "config", "model_from": "project", "project": "app"}) == "claude (from config WORKER_AGENT) · model: opus (from project app)")
t("tui agent line: flags, and the agent's default model", tui.agent_text({"agent": "codex", "model": "", "agent_from": "flag", "model_from": "default"}) == "codex (from spawn --agent) · model: agent default (no model set)" and tui.agent_text({"agent": "c", "model": "m", "agent_from": "flag", "model_from": "flag"}) == "c (from spawn --agent) · model: m (from spawn --model)")
t("tui agent line: older tasks show no source", tui.agent_text({"agent": "claude", "model": ""}) == "claude · model: agent default" and tui.agent_text({"agent": "claude", "model": "x"}) == "claude · model: x")
t("tui agent line: the supervisor's from config", tui.agent_text({"agent": "codex", "model": ""}, True) == "codex (from config SUPERVISOR_AGENT) · model: agent default (no model set in config)" and tui.agent_text({"agent": "claude", "model": "o"}, True) == "claude (from config SUPERVISOR_AGENT) · model: o (from config SUPERVISOR_MODEL)")
t("tui agent marks: ✻ claude, ֎ codex, ✦ antigravity, one cell each; none for other agents or without emoji", (tui.agent_mark("claude", True), tui.agent_mark("codex", True), tui.agent_mark("antigravity", True), tui.agent_mark("script:x", True), tui.agent_mark("claude", False), tui.agent_mark(None, True)) == ("✻ ", "֎ ", "✦ ", "", "", "")
  and all(unicodedata.east_asian_width(m) == "N" and not unicodedata.combining(m) for m in tui.AGENT_MARKS.values()))
t("tui facts put the agent mark before the agent line when emoji are on", ("Agent:", None, "֎ codex · model: agent default") in tui.fact_lines({"agent": "codex"}, "local", "", True)
  and ("Agent:", None, "codex · model: agent default") in tui.fact_lines({"agent": "codex"}, "local", "", False))
t("tui facts show the agent line", ("Agent:", None, "claude (from config WORKER_AGENT) · model: agent default (no model set)") in tui.fact_lines({"agent": "claude", "agent_from": "config", "model_from": "default"}, "local"))
tw, ts = tui.message_template("a1"), tui.message_template("supervisor")
t("tui m: the template says who gets it and how", "# Message to a1." in tw and "# Delivered as a1's next turn; it doesn't interrupt the current one." in tw and "tagged tui:" in ts and all(l.startswith("#") for l in tw.strip().splitlines()))
t("tui m: comment lines are left out, an empty message cancels", tui.message_text(tw + "go left\n\n  # not a comment\n#x\n") == "go left\n\n  # not a comment" and tui.message_text(tw) is None and tui.message_text(" \n") is None)
t("tui m: $VISUAL, then $EDITOR, then vi", (tui.editor_command({"VISUAL": "code -w", "EDITOR": "nano"}), tui.editor_command({"EDITOR": "nano"}), tui.editor_command({"VISUAL": ""})) == (["code", "-w"], ["nano"], ["vi"]))
t("tui m: sends with minion send <id> - (text on stdin)", tui.send_argv("a1", "/m") == ["/m", "send", "a1", "-"])
t("tui facts: the summary comes first, wrapped like any fact; none for older tasks", tui.fact_lines({"summary": "Fix it. Done when green.", "host": "local"}, "local")[:2] == [("Summary:", None, "Fix it. Done when green."), ("Runs on:", "local", "local (this machine)")]
  and tui.fact_lines({"host": "local"}, "local")[0][0] == "Runs on:")
cjk = "日本語のテキストは二列を使います。" * 5
usage = {
    "turns": 3, "token_turns": 2, "input_tokens": 1200, "output_tokens": 10,
    "cache_read_input_tokens": 0, "context_latest_tokens": 100,
    "context_peak_tokens": 200, "context_window_tokens": 4000,
    "inbox_deliveries": {"steering": 1, "watcher": 2, "unknown": 3},
}
t("tui usage labels partial coverage, zero cache, the reported window and inbox deliveries",
  tui.usage_lines(usage) == [
      ("Usage:", None, "1,200 in · 10 out (tokens reported for 2/3 headless turns)"),
      ("Cache:", None, "0 read · unavailable written"),
      ("Context:", None, "100 latest · 200 peak · 4,000 reported window"),
      ("Messages:", None, "inbox deliveries: 1 steering · 2 watcher · 3 unknown"),
  ])
t("tui wraps by terminal columns: wide characters count two, nothing is lost", all(tui.text_width(l) <= 20 for l in tui.wrap(cjk, 20)) and "".join(tui.wrap(cjk, 20)) == cjk
  and tui.wrap("ab cd " * 5, 10) == ["ab cd ab", "cd ab cd", "ab cd ab", "cd"])
mixed = "I 🔬 looked at 🚢🚢🚢 and " + "x" * 50 + " then 長い状態の行です"
t("tui wraps emoji and long words within the width", all(tui.text_width(l) <= 16 for l in tui.wrap(mixed, 16)) and "".join(tui.wrap(mixed, 16)).replace(" ", "") == mixed.replace(" ", ""))
t("tui cuts text to columns, drops emoji selectors and expands tabs", (tui.fit("日本語", 5), tui.fit("ab日", 3), tui.fit("abc", 9), tui.drawn("☁️ x\ty"), tui.text_width("🚢a☁️")) == ("日本", "ab", "abc", "☁ x y", 4))
t("tui x on the supervisor says it can't be closed", tui.action(rows[0], "x") == ("the supervisor can't be closed; stop everything with: minion down", None))
t("tui x on a closed or cleaned-up task says so", tui.action({"id": "z1", "state": "closed"}, "x") == ("z1 is already closed", None)
  and tui.action({"id": "z2", "state": "done", "archived": "1"}, "x") == ("z2 is already closed", None))
p, a = tui.action(rows[1], "x")
t("tui x on a worker asks first, then runs minion done", a == ["done", "a1"] and p == "Close a1? This stops the worker and removes its worktree. [y/N]")
t("tui key hints list x close", "x close" in tui.KEYS)
t("tui reads minion done: closed, refused with the reason, or failed",
  tui.close_result(0, "cleaned up a1\n", "") == ("ok", "cleaned up a1")
  and tui.close_result(1, "", "minion: not cleaning up a1: 2 commit(s) on minion/a1 (x) not pushed (use --discard only if that work should be thrown away)\n") == ("refused", "2 commit(s) on minion/a1 (x) not pushed")
  and tui.close_result(1, "", "minion: cleanup of a1 failed: boom\n") == ("failed", "cleanup of a1 failed: boom")
  and tui.close_result(1, "", "") == ("failed", "minion done failed (1)"))
t("tui the discard confirmation gives the reason and asks for the id", tui.discard_prompt("a1", "2 commit(s) not pushed").startswith("Not closed: 2 commit(s) not pushed. ") and "type a1 and press Enter" in tui.discard_prompt("a1", "x"))
t("tui PRs with their states, or the single pr", tui.pr_lines({"prs": [{"url": "u1", "state": "OPEN"}]}) == ["u1 (OPEN)"] and tui.pr_lines({"prs": [], "pr": "u2"}) == ["u2"])

def run(name, check):
    try:
        check()
    except AssertionError:
        t(name, False)
    else:
        t(name, True)


def host_locations():
    config = "# <name> coder:<workspace>\nbox coder:ws1\nodd ssh:x\n"
    assert [server.where(host, config) for host in ("local", "box", "odd")] == [
        ("local", "local (this machine)"),
        ("remote", "box (Coder workspace ws1)"),
        ("unknown", "odd (not in hosts.conf)"),
    ]
    assert server.with_places([{"host": "box"}, "junk"], config)[0]["place"] == "remote"


run("web reads hosts.conf like host_transport", host_locations)


def agent_formatting():
    records = [
        {"agent": "claude", "model": "o", "agent_from": "project", "model_from": "project", "project": "p"},
        {"agent": "codex", "agent_from": "flag", "model_from": "default"},
        {"agent": "claude", "model": ""},
    ]
    for record in records:
        for supervisor in (False, True):
            assert server.agent_text(record, supervisor) == tui.agent_text(record, supervisor)
    parsed = {"agent": "claude", "model": ""}
    assert server.parse_record("agent=claude\nmodel=\njunk\n") == parsed
    assert tui.parse_record("agent=claude\nmodel=\n") == parsed


run("web and tui word the agent line the same", agent_formatting)


def close_results():
    cases = [
        (0, "cleaned up a\n", ""),
        (1, "", "minion: not cleaning up a: x (y) (use --discard only if that work should be thrown away)"),
        (1, "", "minion: cleanup of a failed: z"),
        (1, "", ""),
    ]
    for case in cases:
        assert server.close_result(*case) == tui.close_result(*case)


run("web and tui read minion done the same", close_results)

sys.exit(bool(failures))
