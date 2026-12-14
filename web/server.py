"""minion's local web page: tasks, each worker's live transcript (read-only),
screen and status log, a box to steer a worker or message the supervisor,
research tasks' report pages (served sandboxed: they are worker-written HTML),
report.md downloads for research and review tasks, and closing a worker
(`minion done <id>`, with `--discard` only when asked for separately).

Standard library only. Binds 127.0.0.1. Every request needs the session cookie,
which is set by opening the sign-in URL from `minion web --url` once.
All data comes from the `minion` CLI, so local and Coder workers look the same.
"""
import hmac
import json
import os
import re
import select
import signal
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

MINION = os.environ["MINION_BIN"]
HOME = Path(os.environ.get("MINION_HOME", Path.home() / ".minion"))
PORT = int(os.environ.get("WEB_PORT", "8787"))
TOKEN = Path(os.environ["WEB_TOKEN_FILE"]).read_text().strip()
COOKIE = "minion_session"
ID_RE = re.compile(r"^(supervisor|[a-z0-9][a-z0-9-]*)$")
PAGE = (Path(__file__).parent / "index.html").read_bytes()
CSP = "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self' 'unsafe-inline'"
# A report page is untrusted HTML: an opaque origin and no scripts, so it cannot call
# /api/* with the session cookie; only inline styles and data: images load.
REPORT_CSP = "sandbox; default-src 'none'; style-src 'unsafe-inline'; img-src data:"


def run(*args, stdin=None, timeout=30):
    env = {**os.environ, "MINION_FROM": "web"}  # tags supervisor messages as sent from this page
    p = subprocess.run([MINION, *args], input=stdin, capture_output=True, text=True, errors="replace", timeout=timeout, env=env)
    return p.returncode, p.stdout, p.stderr


def supervisor_messages(limit=40):
    """Most recent supervisor inbox messages, read or unread, newest last."""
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


def host_transport(host, conf):
    """As host_transport in lib/host.sh (and tui/tui.py): "local", "coder:<workspace>",
    or None for a host hosts.conf (its text is `conf`) doesn't list as coder:<workspace>."""
    if host == "local":
        return "local"
    for line in conf.splitlines():
        words = line.split()
        if words and words[0] == host and not line.startswith("#"):
            t = words[1] if len(words) > 1 else ""
            return t if t.startswith("coder:") and len(t) > 6 else None
    return None


def where(host, conf):
    """Where a task's worker runs, as the TUI's "Runs on" line: (place, text), place
    being "local", "remote" (a Coder workspace) or "unknown"."""
    t = host_transport(host, conf)
    if t == "local":
        return "local", "local (this machine)"
    if t:
        return "remote", f"{host} (Coder workspace {t[6:]})"
    return "unknown", f"{host} (not in hosts.conf)"


def with_places(tasks, conf):
    """Each task dict gets `place` and `runs_on` (see where), and `agent_text`."""
    for t in tasks:
        if isinstance(t, dict):
            t["place"], t["runs_on"] = where(str(t.get("host", "")), conf)
            t["agent_text"] = agent_text(t)
    return tasks


def agent_text(rec, supervisor=False):
    """As agent_text in tui/tui.py (keep the two in step). The agent and model a worker (or the supervisor) runs with, and where each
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


def close_result(code, out, err):
    """As close_result in tui/tui.py (keep the two in step). What `minion done <id>`
    said: ("ok", its last line), ("refused", why: work that hasn't landed, so
    --discard would close it), or ("failed", the error)."""
    if code == 0:
        return "ok", (out.strip().splitlines() or ["closed"])[-1]
    last = re.sub(r"^minion: ", "", (err.strip().splitlines() or [""])[-1])
    m = re.match(r"^not cleaning up [^:]+: (.*?)(?: \(use --discard.*\))?$", last)
    if m:
        return "refused", m.group(1)
    return "failed", last or f"minion done failed ({code})"


def parse_record(text):
    """key=value lines (a task's meta, `minion status supervisor`) as a dict."""
    out = {}
    for line in text.splitlines():
        k, sep, v = line.partition("=")
        if sep and k and " " not in k:
            out[k] = v
    return out


class Handler(BaseHTTPRequestHandler):
    server_version = "minion-web"

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (self.address_string(), fmt % args))

    def authed(self):
        for part in self.headers.get("Cookie", "").split(";"):
            k, _, v = part.strip().partition("=")
            if k == COOKIE and hmac.compare_digest(v, TOKEN):
                return True
        return False

    def send(self, code, body, ctype="application/json", extra=None):
        """`extra` headers are added, or replace the defaults of the same name (CSP)."""
        if not isinstance(body, bytes):
            body = json.dumps(body).encode()
        headers = {"Content-Type": ctype, "Content-Length": str(len(body)), "Cache-Control": "no-store",
                   "X-Content-Type-Options": "nosniff", "Content-Security-Policy": CSP}
        for k, v in (extra or {}).items():
            headers = {h: x for h, x in headers.items() if h.lower() != k.lower()}
            headers[k] = v
        self.send_response(code)
        for k, v in headers.items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urlparse(self.path)
        if url.path == "/":
            t = parse_qs(url.query).get("t", [""])[0]
            if t:
                if not hmac.compare_digest(t, TOKEN):
                    return self.send(403, b"bad token", "text/plain")
                return self.send(303, b"", "text/plain", {
                    "Location": "/",
                    "Set-Cookie": f"{COOKIE}={TOKEN}; HttpOnly; SameSite=Strict; Path=/"})
            if not self.authed():
                return self.send(401, b"Open the URL printed by `minion web --url`.", "text/plain")
            return self.send(200, PAGE, "text/html; charset=utf-8")
        if not self.authed():
            return self.send(401, {"error": "not signed in"})
        if url.path == "/api/tasks":
            code, out, err = run("status", "--json")
            if code:
                return self.send(500, {"error": err.strip()})
            try:
                conf = (HOME / "hosts.conf").read_text(errors="replace")
            except OSError:
                conf = ""
            _, sup, _ = run("status", "supervisor")
            sup = parse_record(sup)
            sup["agent_text"] = agent_text(sup, supervisor=True)
            return self.send(200, {"tasks": with_places(json.loads(out or "[]"), conf), "supervisor": sup})
        m = re.match(r"^/report/([^/]+)$", url.path)
        if m and ID_RE.match(m.group(1)) and m.group(1) != "supervisor":
            return self.report(m.group(1), parse_qs(url.query).get("download", [""])[0] == "1")
        m = re.match(r"^/api/task/([^/]+)/stream$", url.path)
        if m and ID_RE.match(m.group(1)) and m.group(1) != "supervisor":
            return self.stream(m.group(1))
        m = re.match(r"^/api/task/([^/]+)$", url.path)
        if m and ID_RE.match(m.group(1)):
            tid = m.group(1)
            q = parse_qs(url.query)
            lines = q.get("lines", ["300"])[0]
            lines = lines if lines.isdigit() else "300"
            data = {"id": tid}
            if q.get("screen", ["1"])[0] != "0":
                _, screen, serr = run("peek", tid, lines)
                data["screen"] = screen.rstrip() or serr.strip()
            if tid == "supervisor":
                data["messages"] = supervisor_messages()
            else:
                task_dir = HOME / "tasks" / tid
                st = task_dir / "status"
                data["status"] = st.read_text(errors="replace").splitlines()[-100:] if st.exists() else []
                if q.get("saved_usage") == ["1"]:
                    # A closed worker can still be selected after leaving /api/tasks.
                    try:
                        data["saved_usage"] = json.loads((task_dir / "usage.json").read_text())
                    except (OSError, ValueError):
                        data["saved_usage"] = None
                _, attach, _ = run("attach", tid, "--print")
                data["attach"] = attach.strip()
            return self.send(200, data)
        return self.send(404, {"error": "not found"})

    def report(self, tid, download=False):
        """A research task's report page (`minion report <id> --html` fetches it), sandboxed;
        with ?download=1, the same report as markdown (`minion report <id>`, any task
        with a report.md), as an attachment named <id>-report.md."""
        code, out, err = run("report", tid, *([] if download else ["--html"]), timeout=120)
        if code:
            last = (err.strip().splitlines() or ["no report" if download else "no report page"])[-1]
            return self.send(404, {"error": re.sub(r"^minion: ", "", last)})
        extra = {"Content-Security-Policy": REPORT_CSP}
        if download:  # tid matched ID_RE, so it is safe inside the quotes
            extra["Content-Disposition"] = f'attachment; filename="{tid}-report.md"'
            return self.send(200, out.encode(), "text/markdown; charset=utf-8", extra)
        try:
            body = Path(out.strip().splitlines()[-1]).read_bytes()
        except (OSError, IndexError):
            return self.send(404, {"error": "no report page"})
        return self.send(200, body, "text/html; charset=utf-8", extra)

    def stream(self, tid):
        """Server-sent events: the worker's transcript from the start, then live.
        Each event is one JSON object from `minion tail --json` (see lib/render.sh)."""
        env = {**os.environ, "MINION_FROM": "web"}
        proc = subprocess.Popen([MINION, "tail", tid, "--json", "--all"], stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, stdin=subprocess.DEVNULL, env=env, start_new_session=True)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        buf = b""
        try:
            while True:
                ready, _, _ = select.select([proc.stdout], [], [], 15)
                if not ready:
                    self.wfile.write(b": ping\n\n")  # notices a closed tab
                    self.wfile.flush()
                    continue
                chunk = os.read(proc.stdout.fileno(), 65536)
                if not chunk:
                    err = proc.stderr.read().decode(errors="replace").strip().replace("\n", " ")[:300]
                    self.wfile.write(b"event: end\ndata: " + json.dumps({"error": err}).encode() + b"\n\n")
                    self.wfile.flush()
                    break
                buf += chunk
                *lines, buf = buf.split(b"\n")
                out = b"".join(b"data: " + ln + b"\n\n" for ln in lines if ln.strip())
                if out:
                    self.wfile.write(out)
                    self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            try:
                os.killpg(proc.pid, signal.SIGTERM)  # tail, jq and any coder ssh under it
            except ProcessLookupError:
                pass
            proc.wait()

    def do_POST(self):
        if not self.authed():
            return self.send(401, {"error": "not signed in"})
        if self.headers.get("Origin") not in (None, f"http://127.0.0.1:{PORT}", f"http://localhost:{PORT}"):
            return self.send(403, {"error": "bad origin"})
        path = urlparse(self.path).path
        if path == "/api/close":
            return self.close_task()
        if path != "/api/send":
            return self.send(404, {"error": "not found"})
        try:
            n = int(self.headers.get("Content-Length", "0"))
            body = json.loads(self.rfile.read(min(n, 100_000)) or b"{}")
            tid, text = body["id"], body["text"]
        except (ValueError, KeyError, TypeError):
            return self.send(400, {"error": "need id and text"})
        if not ID_RE.match(tid) or not isinstance(text, str) or not text.strip():
            return self.send(400, {"error": "need id and text"})
        code, out, err = run("send", tid, "-", stdin=text)
        return self.send(200 if code == 0 else 500, {"ok": code == 0, "message": (out or err).strip()})

    def close_task(self):
        """Close a worker: `minion done <id>`, plus `--discard` only when the body says
        so (the page asks for that separately, after done refused). 200 when closed,
        409 when refused (`message` says why), 500 when it failed."""
        try:
            n = int(self.headers.get("Content-Length", "0"))
            body = json.loads(self.rfile.read(min(n, 100_000)) or b"{}")
            tid, discard = body["id"], body.get("discard", False)
        except (ValueError, KeyError, TypeError, AttributeError):
            return self.send(400, {"error": "need id"})
        if not isinstance(tid, str) or not ID_RE.match(tid) or not isinstance(discard, bool):
            return self.send(400, {"error": "need id"})
        if tid == "supervisor":
            return self.send(400, {"error": "the supervisor can't be closed"})
        try:
            kind, text = close_result(*run("done", tid, *(["--discard"] if discard else []), timeout=300))
        except subprocess.TimeoutExpired:
            kind, text = "failed", "minion done took too long; check minion status"
        return self.send({"ok": 200, "refused": 409}.get(kind, 500),
                         {"ok": kind == "ok", "refused": kind == "refused", "message": text})


def main():
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    srv.daemon_threads = True  # open transcript streams don't hold up shutdown
    print(f"minion web on http://127.0.0.1:{PORT} (sign in with: minion web --url)", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
