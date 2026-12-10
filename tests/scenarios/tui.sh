#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

"$M" up >/dev/null
"$M" spawn t5 --kind ship --project demo2 --model m-flag --task "Try closing this worker" >/dev/null
wait_for 15 'grep -q "\[t5\] needs-decision" "$MINION_HOME/sup-received.log" 2>/dev/null'

# terminal UI: refuses without a terminal, pure helpers, and a run in a tmux pane
check "tui needs a terminal" '"$M" tui > "$T/tui.out" 2>&1 </dev/null; [ $? != 0 ] && grep -q "minion tui needs a terminal" "$T/tui.out"'
MINION_BIN="$M" python3 -I - "$ROOT/tui" > "$T/tui-helpers" 2>&1 <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import tui, unicodedata

def t(name, ok):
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
t("tui v on a research task opens its report page", tui.action({"id": "s9", "kind": "research"}, "v") == (None, ["report", "s9", "--html", "--open"]))
t("tui d on a research or review task saves its markdown report", tui.action({"id": "s9", "kind": "research"}, "d") == (None, ["report", "s9", "--save"])
  and tui.action({"id": "r1", "kind": "review"}, "d") == (None, ["report", "r1", "--save"]))
t("tui v: only research tasks have a report page", all(tui.action(r, "v") == ("only research tasks have a report page", None)
  for r in (rows[0], {"id": "x1", "kind": "ship"}, {"id": "r1", "kind": "review"})))
t("tui d: only research and review tasks have a report", all(tui.action(r, "d") == ("only research and review tasks have a report", None)
  for r in (rows[0], {"id": "x1", "kind": "ship"})))
t("tui facts: a research task says v opens its report and d downloads the markdown, a review only d",
  ("Report:", None, "v open in your browser · d download (markdown)") in tui.fact_lines({"kind": "research"}, "local")
  and ("Report:", None, "d download (markdown)") in tui.fact_lines({"kind": "review"}, "local")
  and not any(l == "Report:" for l, _, _ in tui.fact_lines({"kind": "ship"}, "local")))
t("tui key hints list v and d", "v report" in tui.KEYS and "d download" in tui.KEYS)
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
PY
while read -r res name; do if [ "$res" = ok ]; then pass "$name"; else fail "$name"; fi; done < "$T/tui-helpers"
grep -q "^ok   tui PRs" "$T/tui-helpers" || { fail "tui helpers ran"; cat "$T/tui-helpers"; }
tmux new-session -d -s tuitest -x 120 -y 30 "$(printf '%q ' "$M") tui"
wait_for 10 'tmux capture-pane -p -t tuitest 2>/dev/null | grep -q "^minion · .* task(s), "'
check "tui lists the supervisor and tasks, local ones with 💻 and their kind's badge" 'tmux capture-pane -p -t tuitest | grep -q "^ supervisor" && tmux capture-pane -p -t tuitest | grep -qE "^ (💻 🚢 |L  sh )t5 "'
tmux capture-pane -p -t tuitest > "$T/tui.screen"
check "tui shows the supervisor's agent and model" 'grep -q "│ Agent: script:" "$T/tui.screen" && grep -q "SUPERVISOR_AGENT)" "$T/tui.screen" && grep -q "agent default" "$T/tui.screen"'
check "tui emoji keep the columns straight" 'python3 -I "$ROOT/tests/columns.py" "$T/tui.screen" │ 34'
tmux send-keys -t tuitest Down
wait_for 10 'tmux capture-pane -p -t tuitest | grep -q "│ Summary: "'
check "tui shows the selected task's summary first in its facts" 'tmux capture-pane -p -t tuitest | awk "/│ Summary: /{s=NR} /│ Runs on:/{r=NR} END{exit !(s && r > s)}"'
tmux send-keys -t tuitest Up
wait_for 10 'tmux capture-pane -p -t tuitest | grep -q "│ supervisor · Enter"'
tmux send-keys -t tuitest Enter
wait_for 10 'tmux list-windows -t tuitest -F "#W" | grep -q "^supervisor$"'
check "tui inside tmux opens the session in a new window and keeps running" 'tmux list-windows -t tuitest -F "#W" | grep -q "^supervisor$" && tmux capture-pane -p -t tuitest:0 | grep -q "^ supervisor"'
tmux kill-window -t tuitest:supervisor 2>/dev/null
tmux send-keys -t tuitest:0 q
wait_for 10 '! tmux has-session -t tuitest 2>/dev/null'
check "tui quits on q" '! tmux has-session -t tuitest 2>/dev/null'
# Long summaries and status lines with wide characters stay inside the detail pane:
# a fake minion and home, so this doesn't depend on the live tasks above.
mkdir -p "$T/wide/home/tasks/w1"
printf '#!/bin/sh\n[ "$1 $2" = "status --json" ] && cat "%s"\nexit 0\n' "$T/wide/status.json" > "$T/wide/minion"
chmod +x "$T/wide/minion"
python3 -I - "$T/wide" <<'PY'
import json, sys
d = sys.argv[1]
summary = "日本語のテキストは二列を使います。" * 4 + " then 🚢🚢 and ☁️ " * 3 + "x" * 150
json.dump([{"id": "w1", "kind": "ship", "host": "local", "mode": "headless", "state": "working", "summary": summary},
           {"id": "taken-over-with-a-very-long-task-id", "kind": "ship", "host": "local", "mode": "headless", "state": "paused", "take": "live", "queued": 3},
           {"id": "w3", "kind": "research", "host": "local", "mode": "headless", "state": "working", "take": "editing", "queued": 0}], open(d + "/status.json", "w"))
open(d + "/home/tasks/w1/status", "w").write("1765000000 working: " + "長い状態の行です、" * 15 + "\n1765000001 paused: I 🔬 looked ☁️ at it " + "word " * 40 + "\n")
PY
tmux new-session -d -s tuiwide -x 90 -y 30 "MINION_TUI_TIMING=$(printf '%q' "$T/wide/timing.log") MINION_HOME=$(printf '%q' "$T/wide/home") MINION_BIN=$(printf '%q' "$T/wide/minion") python3 -I $(printf '%q' "$ROOT/tui/tui.py")"
wait_for 10 'tmux capture-pane -p -t tuiwide 2>/dev/null | grep -q "^minion · .* task(s), "'
tmux send-keys -t tuiwide Down
wait_for 10 'tmux capture-pane -p -t tuiwide | grep -q "│ Summary: "'
sleep 0.5
tmux capture-pane -p -t tuiwide > "$T/tui-wide.screen"
check "tui wraps long lines with wide characters inside the detail pane" 'python3 -I "$ROOT/tests/columns.py" "$T/tui-wide.screen" │ 34 && [ "$(sed -n "2,29p" "$T/tui-wide.screen" | grep -vc "│")" = 0 ] && grep -q "│ Summary:  日本語" "$T/tui-wide.screen" && grep -q "paused: I 🔬 looked" "$T/tui-wide.screen"'
tmux send-keys -t tuiwide Down
wait_for 10 'tmux capture-pane -p -t tuiwide | grep -q "TAKEN OVER · 3 messages waiting"'
sleep 0.5
tmux capture-pane -p -t tuiwide > "$T/tui-take.screen"
check "tui marks a taken-over task in its row (over a long id) and its detail, with the waiting count; an edit hold more quietly" 'grep -qE "^ .* taken-ove TAKEN \+3 paused +│" "$T/tui-take.screen" && grep -q "│  TAKEN OVER · 3 messages waiting" "$T/tui-take.screen" && grep -qE "^ .* w3 +edit working +│" "$T/tui-take.screen" && ! grep -q "(taken)" "$T/tui-take.screen" && python3 -I "$ROOT/tests/columns.py" "$T/tui-take.screen" │ 34'
check "tui MINION_TUI_TIMING logs the first paint, each minion call and when tasks show" 'grep -q "ms first paint$" "$T/wide/timing.log" && grep -q "ms minion status --json (exit 0)$" "$T/wide/timing.log" && grep -qE "ms refresh \(cached\): 2 minion calls, [0-9]+ task\(s\)$" "$T/wide/timing.log" && grep -qE "ms tasks shown: [0-9]+ task\(s\)$" "$T/wide/timing.log"'
tmux kill-session -t tuiwide
# status --json --cached (the TUI's first look) never waits on coder ssh: a Coder
# worker's live state comes from the cache however old, or is unknown.
mkdir -p "$T/far/home/tasks/r1" "$T/far/bin" "$T/far/home/state"; echo "far coder:wsx" > "$T/far/home/hosts.conf"
printf 'id=r1\nkind=ship\nhost=far\nstate=working\nmode=headless\ntask_dir=/nowhere/r1\n' > "$T/far/home/tasks/r1/meta"
printf '#!/bin/sh\necho "$*" >> "%s"\necho "r1 - 2"\n' "$T/far/coder.calls" > "$T/far/bin/coder"; chmod +x "$T/far/bin/coder"
FAR() { MINION_HOME="$T/far/home" PATH="$T/far/bin:$PATH" MINION_TUI_TIMING="$T/far/timing.log" "$M" status --json "$@"; }
check "status --json --cached skips coder ssh and leaves the live state unknown" '[ "$(FAR --cached | jq -c ".[0] | [.take, .queued]")" = "[\"\",null]" ] && [ ! -e "$T/far/coder.calls" ]'
check "status --json asks the Coder host and caches its answer" '[ "$(FAR | jq -c ".[0].queued")" = 2 ] && [ "$(grep -c . "$T/far/coder.calls")" = 1 ] && [ -s "$T/far/home/state/live.far" ]'
printf 'at 1\nr1 - 5\n' > "$T/far/home/state/live.far"
check "status --json --cached uses a stale cache rather than connecting" '[ "$(FAR --cached | jq -c ".[0].queued")" = 5 ] && [ "$(grep -c . "$T/far/coder.calls")" = 1 ]'
check "status --json rejects unknown options" '! FAR --nope 2>/dev/null'
check "MINION_TUI_TIMING logs each host's live-state lookup and status --json" 'grep -q "ms task_live far: 1 task(s) via no usable cache$" "$T/far/timing.log" && grep -q "ms task_live far: 1 task(s) via coder ssh$" "$T/far/timing.log" && grep -q "ms status --json --cached: 1 task(s)$" "$T/far/timing.log"'
# m: write a message in $EDITOR (a script that adds a line, or fails) and send it
printf '#!/bin/sh\n[ -e "%s" ] && exit 1\nfind "$1" -perm 600 > "%s"\necho "steer from the tui" >> "$1"\n' "$T/editor.fail" "$T/editor.perm" > "$T/editor.sh"; chmod +x "$T/editor.sh"
tmux new-session -d -s tuimsg -x 120 -y 30 "env -u VISUAL EDITOR=$(printf '%q' "$T/editor.sh") $(printf '%q ' "$M") tui"
wait_for 10 'tmux capture-pane -p -t tuimsg 2>/dev/null | grep -q "^minion · .* task(s), "'
check "tui footer lists m message" 'tmux capture-pane -p -t tuimsg | grep -q "m message"'
tmux send-keys -t tuimsg m
wait_for 10 'grep -q "^tui: steer from the tui$" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "tui m sends to the supervisor, tagged tui:, without the comments" 'grep -q "^tui: steer from the tui$" "$MINION_HOME/sup-received.log" && ! grep -q "^# Message to supervisor" "$MINION_HOME/sup-received.log"'
wait_for 5 'tmux capture-pane -p -t tuimsg | grep -q "sent to supervisor"'
check "tui m shows the answer and deletes the 0600 temp file" 'tmux capture-pane -p -t tuimsg | grep -q "sent to supervisor" && [ -s "$T/editor.perm" ] && [ ! -e "$(cat "$T/editor.perm")" ]'
touch "$T/editor.fail"; N=$(grep -c "^tui:" "$MINION_HOME/sup-received.log")
tmux send-keys -t tuimsg m
wait_for 5 'tmux capture-pane -p -t tuimsg | grep -q "cancelled"'
check "tui m cancels when the editor fails" 'tmux capture-pane -p -t tuimsg | grep -q "cancelled" && sleep 1 && [ "$(grep -c "^tui:" "$MINION_HOME/sup-received.log")" = "$N" ]'
tmux send-keys -t tuimsg q
wait_for 10 '! tmux has-session -t tuimsg 2>/dev/null'

# closing a worker from the terminal UI: x, y; refused; the id typed out discards
tmux new-session -d -s tuiclose -x 160 -y 30 "$(printf '%q ' "$M") tui"
wait_for 10 'tmux capture-pane -p -t tuiclose 2>/dev/null | grep -q "^minion · .* task(s), "'
check "tui footer lists x close" 'tmux capture-pane -p -t tuiclose | grep -q "x close"'
tmux send-keys -t tuiclose x
wait_for 5 'tmux capture-pane -p -t tuiclose | grep -q "the supervisor can.t be closed"'
check "tui x on the supervisor says it can't be closed" 'tmux capture-pane -p -t tuiclose | grep -q "the supervisor can.t be closed"'
tmux send-keys -t tuiclose Down
wait_for 10 'tmux capture-pane -p -t tuiclose | grep -q "│ State: "'
tmux send-keys -t tuiclose x
wait_for 5 'tmux capture-pane -p -t tuiclose | grep -q "Close t5? This stops the worker and removes its worktree. \[y/N\]"'
check "tui x asks before closing" 'tmux capture-pane -p -t tuiclose | grep -q "Close t5? This stops the worker and removes its worktree. \[y/N\]"'
tmux send-keys -t tuiclose n
sleep 1
check "tui any other key cancels the close" '! tmux capture-pane -p -t tuiclose | grep -q "Close t5?" && [ -d "$MINION_HOME/host/worktrees/t5" ]'
tmux send-keys -t tuiclose x; wait_for 5 'tmux capture-pane -p -t tuiclose | grep -q "Close t5?"'; tmux send-keys -t tuiclose y
wait_for 15 'tmux capture-pane -p -t tuiclose | grep -q "Not closed: .*type t5 and press Enter"'
check "tui shows why minion done refused and asks for the id" 'tmux capture-pane -p -t tuiclose | grep -q "Not closed: .*commit.*type t5 and press Enter" && [ -d "$MINION_HOME/host/worktrees/t5" ]'
tmux send-keys -t tuiclose t 4 Enter
wait_for 5 'tmux capture-pane -p -t tuiclose | grep -q "cancelled: t5 is still open"'
check "tui a wrong id discards nothing" 'tmux capture-pane -p -t tuiclose | grep -q "cancelled: t5 is still open" && [ -d "$MINION_HOME/host/worktrees/t5" ]'
tmux send-keys -t tuiclose x; wait_for 5 'tmux capture-pane -p -t tuiclose | grep -q "Close t5?"'; tmux send-keys -t tuiclose y
wait_for 15 'tmux capture-pane -p -t tuiclose | grep -q "type t5 and press Enter"'
tmux send-keys -t tuiclose t 5 Enter
wait_for 15 'tmux capture-pane -p -t tuiclose | grep -q "cleaned up t5"'
check "tui typing the id discards and closes the worker" 'tmux capture-pane -p -t tuiclose | grep -q "cleaned up t5" && [ ! -d "$MINION_HOME/host/worktrees/t5" ] && grep -qx state=closed "$MINION_HOME/tasks/t5/meta"'
tmux send-keys -t tuiclose q
wait_for 10 '! tmux has-session -t tuiclose 2>/dev/null'

spawn_headless h1 --task "Follow a transcript"
"$M" send h1 followed >/dev/null
wait_for 15 'idle h1 done'
H1T="$MINION_HOME/host/tasks/h1/transcript.jsonl"
# the terminal UI shows a worker's output in less, following, and q stops the follow
tmux new-session -d -s tuiless -x 120 -y 30 "$(printf '%q ' "$M") tui"
wait_for 10 'tmux capture-pane -p -t tuiless 2>/dev/null | grep -q "^minion · .* task(s), "'
N=$("$M" status --json | jq 'map(.id) | index("h1")'); for _ in $(seq 0 "$N"); do tmux send-keys -t tuiless j; done
wait_for 10 'tmux capture-pane -p -t tuiless | grep -q "Mode: *headless"'
tmux send-keys -t tuiless Enter
wait_for 15 'tmux capture-pane -p -t tuiless | grep -qE "Waiting for data|h1 · F follow"'   # less +F shows its waiting line, not the -P prompt
check "tui Enter on a worker follows its output in less" 'tmux capture-pane -p -t tuiless | grep -q "followed" && pgrep -f "$H1T" >/dev/null'
tmux send-keys -t tuiless C-c; sleep 0.5; tmux send-keys -t tuiless q
wait_for 10 'tmux capture-pane -p -t tuiless | grep -q "^ supervisor"'
wait_for 5 '! pgrep -f "$H1T" >/dev/null'
check "tui Ctrl-C and q in less come back and stop the tail" 'tmux capture-pane -p -t tuiless | grep -q "Mode: *headless" && ! pgrep -f "$H1T" >/dev/null'
tmux send-keys -t tuiless q
wait_for 10 '! tmux has-session -t tuiless 2>/dev/null'

finish
