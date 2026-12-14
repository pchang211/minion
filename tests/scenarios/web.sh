#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

enable_web
"$M" up >/dev/null
SUM3="Show this summary in the web page."
"$M" spawn t3 --kind ship --project demo --task "Web worker" --summary "$SUM3" >/dev/null
"$M" spawn t5 --kind ship --project demo2 --model m-flag --task "Model badge" >/dev/null
wait_for 15 'grep -q "\[t3\] needs-decision" "$MINION_HOME/sup-received.log" 2>/dev/null'
"$M" send t3 "show it" >/dev/null
wait_for 15 'grep -q "\[t3\] done" "$MINION_HOME/sup-received.log" 2>/dev/null'
"$M" spawn t2 --kind research --project demo --task "What is the answer?" >/dev/null
wait_for 15 'grep -q "\[t2\] done" "$MINION_HOME/sup-received.log" 2>/dev/null'
"$M" done t2 >/dev/null

# web page
PORT=$(sed -n "s/^WEB_PORT=//p" "$MINION_HOME/config" | tail -n 1); W="http://127.0.0.1:$PORT"
wait_for 10 'curl -s -o /dev/null "$W/"'
URL=$("$M" web --url)
check "web refuses without the cookie" '[ "$(curl -s -o /dev/null -w "%{http_code}" "$W/api/tasks")" = 401 ]'
check "web sign-in sets the cookie" 'curl -s -c "$T/jar" -o /dev/null "$URL" && grep -q minion_session "$T/jar"'
check "web lists tasks" 'curl -s -b "$T/jar" "$W/api/tasks" | jq -e ".tasks | map(.id) | index(\"t3\")" >/dev/null'
check "web lists each task's summary" 'curl -s -b "$T/jar" "$W/api/tasks" | jq -e --arg s "$SUM3" ".tasks[] | select(.id == \"t3\") | .summary == \$s" >/dev/null'
check "web task lists include the usage aggregate" 'curl -s -b "$T/jar" "$W/api/tasks" | jq -e ".tasks[] | select(.id == \"t3\") | .usage | .input_tokens == null and .inbox_deliveries.steering == 1" >/dev/null'
check "the selected closed task can read its saved usage after leaving the list" 'curl -s -b "$T/jar" "$W/api/tasks" | jq -e "all(.tasks[]; .id != \"t2\")" >/dev/null && curl -s -b "$T/jar" "$W/api/task/t2?screen=0&saved_usage=1" | jq -e --slurpfile snapshot "$MINION_HOME/tasks/t2/usage.json" ".saved_usage != null and .saved_usage == \$snapshot[0]" >/dev/null'
check "saved usage can be unavailable" 'curl -s -b "$T/jar" "$W/api/task/no-such-task?screen=0&saved_usage=1" | jq -e "has(\"saved_usage\") and .saved_usage == null" >/dev/null'
check "web page shows summaries as text only" 'P=$(curl -s -b "$T/jar" "$W/"); printf %s "$P" | grep -q "className: \"sum\", textContent: summary" && printf %s "$P" | grep -q "p.about.textContent = t.summary" && ! printf %s "$P" | grep -q "innerHTML.*summary"'
check "web says where each worker runs" 'curl -s -b "$T/jar" "$W/api/tasks" | jq -e ".tasks[] | select(.id == \"t3\") | .place == \"local\" and .runs_on == \"local (this machine)\"" >/dev/null'
check "web says each worker's agent and model and where they came from" 'curl -s -b "$T/jar" "$W/api/tasks" | jq -e --arg a "script:$ROOT/tests/fake-worker.sh" ".tasks[] | select(.id == \"t5\") | .agent_text == \"\(\$a) (from config WORKER_AGENT) · model: m-flag (from spawn --model)\"" >/dev/null'
check "web shows the supervisor's agent and model from config" 'curl -s -b "$T/jar" "$W/api/tasks" | jq -e --arg a "script:$ROOT/tests/fake-supervisor.sh" ".supervisor.agent_text == \"\(\$a) (from config SUPERVISOR_AGENT) · model: agent default (no model set in config)\"" >/dev/null'
check "web page draws inline Anthropic, OpenAI and Google logos by the agent, fetching nothing" 'P=$(curl -s -b "$T/jar" "$W/"); printf %s "$P" | grep -q "^  claude: .<path fill=\"currentColor\"" && printf %s "$P" | grep -q "^  codex: .<g fill=\"none\" stroke=\"currentColor\"" && printf %s "$P" | grep -q "^  antigravity: .<path fill=\"currentColor\"" && printf %s "$P" | grep -q "logo(t.agent)" && printf %s "$P" | grep -q "<title>\${agent}</title>" && ! printf %s "$P" | grep -Eq "<img|src=|url\("'
check "web shows a worker screen" 'curl -s -b "$T/jar" "$W/api/task/t3" | jq -e ".screen | length > 0" >/dev/null'
curl -s -b "$T/jar" -H "Content-Type: application/json" -d '{"id":"t3","text":"from the web"}' "$W/api/send" >/dev/null
check "web steers a worker" 'grep -rq "from the web" "$MINION_HOME/host/tasks/t3/inbox/"'
curl -s -b "$T/jar" -H "Content-Type: application/json" -d '{"id":"supervisor","text":"hi from the page"}' "$W/api/send" >/dev/null
wait_for 10 'grep -q "^web: hi from the page" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "web messages to the supervisor are tagged web:" 'grep -q "^web: hi from the page" "$MINION_HOME/sup-received.log"'
check "web serves a research task's report page, sandboxed by exactly one CSP" 'curl -s -D "$T/rp.h" -o "$T/rp.body" -b "$T/jar" "$W/report/t2" && head -n 1 "$T/rp.h" | grep -q " 200" && grep -q "Answer: 42" "$T/rp.body" && [ "$(grep -ci "^content-security-policy:" "$T/rp.h")" = 1 ] && grep -i "^content-security-policy:" "$T/rp.h" | grep -q "sandbox; default-src .none."'
check "web downloads the markdown report as an attachment, still sandboxed" 'curl -s -D "$T/rp.h" -o "$T/rp.body" -b "$T/jar" "$W/report/t2?download=1" && head -n 1 "$T/rp.h" | grep -q " 200" && cmp -s "$T/rp.body" "$MINION_HOME/tasks/t2/report.md" && ! grep -q "<h1>" "$T/rp.body" && grep -i "^content-type:" "$T/rp.h" | grep -q "text/markdown" && grep -i "^content-disposition:" "$T/rp.h" | grep -q "attachment; filename=\"t2-report.md\"" && [ "$(grep -ci "^content-security-policy:" "$T/rp.h")" = 1 ] && grep -i "^content-security-policy:" "$T/rp.h" | grep -q "sandbox; default-src .none."'
check "a download for a task without a report gets 404" 'curl -s -o "$T/rp.404" -w "%{http_code}" -b "$T/jar" "$W/report/t3?download=1" | grep -q 404 && jq -e ".error | test(\"t3 has no report yet\")" "$T/rp.404" >/dev/null'
check "viewing a report page is not a download" 'curl -s -D "$T/rp.h2" -o /dev/null -b "$T/jar" "$W/report/t2" && ! grep -qi "^content-disposition:" "$T/rp.h2"'
check "a report download needs the sign-in cookie" '[ "$(curl -s -o /dev/null -w "%{http_code}" "$W/report/t2?download=1")" = 401 ]'
check "the report page needs the sign-in cookie" '[ "$(curl -s -o /dev/null -w "%{http_code}" "$W/report/t2")" = 401 ]'
check "a task without a report page gets 404" 'curl -s -o "$T/rp.404" -w "%{http_code}" -b "$T/jar" "$W/report/t3" | grep -q 404 && jq -e ".error | test(\"t3 has no report page yet\")" "$T/rp.404" >/dev/null'
check "the web page links research tasks to their report page" 'curl -s -b "$T/jar" "$W/" | grep -q "/report/\${encodeURIComponent(selected)}" && curl -s -b "$T/jar" "$W/" | grep -q "if (k === \"research\") p.facts.append"'
check "the web page has a markdown Download link for research and review tasks" 'curl -s -b "$T/jar" "$W/" > "$T/page.html" && grep -q "/report/\${encodeURIComponent(selected)}?download=1" "$T/page.html" && grep -q "download: \`\${selected}-report.md\`" "$T/page.html" && grep -q "k === \"research\" || k === \"review\"" "$T/page.html"'
check "the web page shows a finished research task as report ready, kept open" 'curl -s -b "$T/jar" "$W/" > "$T/page.html" && grep -q "const kept = t => t.state === \"done\" && kindOf(t) === \"research\" && t.archived !== \"1\";" "$T/page.html" && grep -q "kept(t) ? \"report ready\" : t.state" "$T/page.html" && grep -q "if (kept(t)) p.facts.append(\" · finished; open until you close it\");" "$T/page.html" && [ "$(grep -c "stateBadge(t)" "$T/page.html")" = 2 ]'
check "the web page shows each kind as a pill with its icon and word" 'curl -s -b "$T/jar" "$W/" > "$T/page.html" && grep -q "ship: { icon: \"🚢\"" "$T/page.html" && grep -q "research: { icon: \"🔬\"" "$T/page.html" && grep -q "review: { icon: \"👀\"" "$T/page.html" && grep -q "\.kind\.research { color:var(--k-research); }" "$T/page.html" && [ "$(grep -c -- "--k-research:" "$T/page.html")" = 2 ]'
check "web rejects a foreign origin" '[ "$(curl -s -o /dev/null -w "%{http_code}" -b "$T/jar" -H "Origin: http://evil.test" -d "{}" "$W/api/send")" = 403 ]'

# closing a worker from the web page: POST /api/close runs minion done, --discard only when asked
CL() { curl -s -o "$T/close.out" -w "%{http_code}" -b "$T/jar" -H "Content-Type: application/json" -d "$1" "$W/api/close"; }
check "web close needs the sign-in cookie" '[ "$(curl -s -o /dev/null -w "%{http_code}" -H "Content-Type: application/json" -d "{\"id\":\"t3\"}" "$W/api/close")" = 401 ]'
check "web close rejects a foreign origin" '[ "$(curl -s -o /dev/null -w "%{http_code}" -b "$T/jar" -H "Origin: http://evil.test" -d "{\"id\":\"t3\"}" "$W/api/close")" = 403 ]'
check "web close is POST only" '[ "$(curl -s -o /dev/null -w "%{http_code}" -b "$T/jar" "$W/api/close")" = 404 ]'
check "web close refuses the supervisor and bad requests" '[ "$(CL "{\"id\":\"supervisor\"}")" = 400 ] && [ "$(CL "{\"id\":\"../x\"}")" = 400 ] && [ "$(CL "{\"id\":\"t3\",\"discard\":\"yes\"}")" = 400 ] && [ "$(CL "[]")" = 400 ] && [ -d "$MINION_HOME/host/worktrees/t3" ]'
check "web close of a worker with unlanded work is refused with the reason" '[ "$(CL "{\"id\":\"t3\"}")" = 409 ] && jq -e ".refused == true and .ok == false and (.message | test(\"commit.s. on .* not\"))" "$T/close.out" >/dev/null && [ -d "$MINION_HOME/host/worktrees/t3" ] && tmux has-session -t minion-t3'
check "web close with discard closes it" '[ "$(CL "{\"id\":\"t3\",\"discard\":true}")" = 200 ] && jq -e ".ok == true and .message == \"cleaned up t3\"" "$T/close.out" >/dev/null && [ ! -d "$MINION_HOME/host/worktrees/t3" ] && ! tmux has-session -t minion-t3 2>/dev/null && grep -qx state=closed "$MINION_HOME/tasks/t3/meta"'
curl -s -b "$T/jar" "$W/" > "$T/page.html"
check "the web page marks take-overs with a pill in the list and the header: filled when taken over, outlined when pending or on hold, with the waiting count" 'grep -q "t.summary || \"\", takeBadge(t))));" "$T/page.html" && grep -q "p.title.replaceChildren(selected, stateBadge(t), takeBadge(t));" "$T/page.html" && grep -q "live: { text: \"✋ TAKEN OVER\"" "$T/page.html" && grep -q "\.takeover\.live { background:var(--take); color:var(--bg); }" "$T/page.html" && grep -q "\.takeover\.pending, \.takeover\.editing { color:var(--take); border-style:dashed;" "$T/page.html" && grep -q "· ✉ \${t.queued}" "$T/page.html" && [ "$(grep -c -- "--take:" "$T/page.html")" = 2 ] && ! grep -q "taken over\" : \"\"" "$T/page.html"'
check "the web page has Close worker, confirmed, and Discard and close, which needs the id typed" 'grep -q "textContent: \"Close worker\"" "$T/page.html" && grep -q "confirm(\`Close \${id}? This stops the worker and removes its worktree.\`)" "$T/page.html" && grep -q "textContent: \"Discard and close…\"" "$T/page.html" && grep -q "typed.trim() !== id" "$T/page.html" && grep -q "if (!isSup) {" "$T/page.html"'

spawn_headless h1 --task "Stream a transcript"
"$M" send h1 followed >/dev/null
wait_for 15 'idle h1 done'
# The endpoint stays open for new events. Stop when the expected turn arrives.
python3 -IB - "$URL" "$W/api/task/h1/stream" > "$T/sse" <<'PY_SSE'
from http.cookiejar import CookieJar
import sys
from urllib.request import build_opener, HTTPCookieProcessor

opener = build_opener(HTTPCookieProcessor(CookieJar()))
opener.open(sys.argv[1], timeout=12).close()
with opener.open(sys.argv[2], timeout=12) as stream:
    for line in stream:
        sys.stdout.buffer.write(line)
        if line.startswith(b"data: ") and b"followed" in line:
            break
PY_SSE
check "the web page streams the transcript" 'grep -q "^data: {\"k\":\"turn\"" "$T/sse" && grep -q "followed" "$T/sse"'
check "the transcript stream needs the sign-in cookie" '[ "$(curl -s -o /dev/null -w "%{http_code}" --max-time 4 "$W/api/task/h1/stream")" = 401 ]'
check "the page can skip the screen" 'curl -s -b "$T/jar" "$W/api/task/h1?screen=0" | jq -e "has(\"screen\") | not" >/dev/null'

finish
