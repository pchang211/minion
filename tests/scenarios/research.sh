#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

"$M" up >/dev/null

# research task: report comes back
"$M" spawn t2 --kind research --project demo --task "What is the answer?" >/dev/null
wait_for 15 'grep -q "\[t2\] done: the answer is 42" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "research task finished" 'grep -q "\[t2\] done" "$MINION_HOME/sup-received.log"'
check "a research task gets the research brief and definition of done" 'grep -q "^# Task t2 (research)" "$MINION_HOME/host/tasks/t2/brief.md" && grep -q "^# Definition of done (research)" "$MINION_HOME/host/tasks/t2/brief.md" && [ "$(sed -n "s/^kind=//p" "$MINION_HOME/tasks/t2/meta")" = research ]'
check "research report readable" '"$M" report t2 | grep -q "Answer: 42"'
# its report page: fetched to the task folder, opened, refused when missing or too big
RP="$MINION_HOME/host/tasks/t2/report.html"
check "research report page is fetched to the task folder" '[ "$("$M" report t2 --html)" = "$MINION_HOME/tasks/t2/report.html" ] && cmp -s "$RP" "$MINION_HOME/tasks/t2/report.html"'
mkdir -p "$T/opener"; printf '#!/bin/sh\necho "$1" > "%s"\n' "$T/opened" > "$T/opener/open"; cp "$T/opener/open" "$T/opener/xdg-open"; chmod +x "$T/opener/open" "$T/opener/xdg-open"
check "report --open opens the page in the browser" 'PATH="$T/opener:$PATH" "$M" report t2 --html --open >/dev/null && [ "$(cat "$T/opened")" = "$MINION_HOME/tasks/t2/report.html" ]'
check "report --open needs --html" '"$M" report t2 --open 2>&1 | grep -q "needs --html"'
# --save: a copy in ~/Downloads by default, or at a path (file or folder); never overwrites without --force
mkdir -p "$T/dl"
check "report --html --save copies the page to ~/Downloads" '[ "$(HOME="$T/userhome" "$M" report t2 --html --save)" = "$T/userhome/Downloads/t2-report.html" ] && cmp -s "$RP" "$T/userhome/Downloads/t2-report.html"'
check "report --save without --html saves report.md" '[ "$(HOME="$T/userhome" "$M" report t2 --save)" = "$T/userhome/Downloads/t2-report.md" ] && grep -q "Answer: 42" "$T/userhome/Downloads/t2-report.md"'
check "report --save into a folder names the file <id>-report.html" '[ "$("$M" report t2 --html --save "$T/dl")" = "$T/dl/t2-report.html" ] && cmp -s "$RP" "$T/dl/t2-report.html"'
check "report --save to a file path, relative paths made absolute" '[ "$(cd "$T/dl" && "$M" report t2 --html --save mine.html)" = "$T/dl/mine.html" ] && cmp -s "$RP" "$T/dl/mine.html"'
echo keep > "$T/dl/mine.html"
check "report --save refuses to overwrite a file" '! "$M" report t2 --html --save "$T/dl/mine.html" >/dev/null 2>"$T/rp.err" && grep -q "already exists; add --force" "$T/rp.err" && [ "$(cat "$T/dl/mine.html")" = keep ]'
check "report --save --force overwrites it" '[ "$("$M" report t2 --html --save "$T/dl/mine.html" --force)" = "$T/dl/mine.html" ] && cmp -s "$RP" "$T/dl/mine.html"'
check "report --save into a missing folder is refused" '! "$M" report t2 --html --save "$T/nope/x.html" >/dev/null 2>"$T/rp.err" && grep -q "no such folder" "$T/rp.err"'
check "report --force needs --save" '"$M" report t2 --force 2>&1 | grep -q "needs --save"'
mv "$RP" "$RP.keep"
check "a research task without a report page says so" '! "$M" report t2 --html >/dev/null 2>"$T/rp.err" && grep -q "t2 has no report page yet" "$T/rp.err"'
head -c 5242881 /dev/zero > "$RP"
check "a report page over 5 MB is refused" '! "$M" report t2 --html >/dev/null 2>"$T/rp.err" && grep -q "t2.s report page is over 5 MB" "$T/rp.err"'
mv "$RP.keep" "$RP"; rm -f "$MINION_HOME/tasks/t2/report.html"
check "research cleanup keeps the report" '"$M" done t2 >/dev/null && grep -q "Answer: 42" "$MINION_HOME/tasks/t2/report.md"'
check "research cleanup keeps the report page" 'grep -q "<h1>Answer: 42</h1>" "$MINION_HOME/tasks/t2/report.html"'
check "a cleaned-up research task's page comes from its local copy" '[ "$("$M" report t2 --html)" = "$MINION_HOME/tasks/t2/report.html" ]'
check "spawn usage and the kind error name research" '"$M" spawn 2>&1 | grep -q "kind ship|research|review" && "$M" spawn zz --kind nope --project demo --task x 2>&1 | grep -q "kind must be ship, research or review"'
check "--kind scout is gone: research replaces it" '"$M" spawn zy --kind scout --project demo --task x 2>&1 | grep -q "kind must be ship, research or review" && ! [ -e "$MINION_HOME/tasks/zy" ]'

check "research summary defaults to its short task text" '[ "$(sed -n "s/^summary=//p" "$MINION_HOME/tasks/t2/meta")" = "What is the answer?" ]'

finish
