#!/usr/bin/env bash
set -u
. "$(dirname "$0")/../scenario.sh"

"$M" up >/dev/null

REPORT_TASKS="$MINION_HOME/host/tasks"
report_meta() { grep -qx "$2" "$MINION_HOME/tasks/$1/meta"; }
report_brief() {
  local brief="$REPORT_TASKS/$1/brief.md"
  grep -qF 'In both Markdown and HTML, put a **Summary** section immediately after the report title.' "$brief" &&
    grep -qF 'In one to three short sentences or bullets' "$brief" &&
    grep -qF 'below the main findings' "$brief" &&
    grep -qF 'Match the content, sections, and order in both files' "$brief" &&
    grep -qF 'inline `<style>`, no `<script>`' "$brief" &&
    grep -qF 'done: <one-line answer>' "$brief"
}
builtin_report() {
  report_meta "$1" report_skill_from=builtin &&
    [ ! -e "$REPORT_TASKS/$1/report-skill" ] &&
    grep -qF 'After the Summary, present the main findings' "$REPORT_TASKS/$1/brief.md" &&
    report_brief "$1"
}

# research task: report comes back
"$M" spawn t2 --kind research --project demo --task "What is the answer?" >"$T/report-default.out" 2>&1
wait_for 15 'grep -q "\[t2\] done: the answer is 42" "$MINION_HOME/sup-received.log" 2>/dev/null'
check "research task finished" 'grep -q "\[t2\] done" "$MINION_HOME/sup-received.log"'
check "a research task gets the research brief and definition of done" 'grep -q "^# Task t2 (research)" "$MINION_HOME/host/tasks/t2/brief.md" && grep -q "^# Definition of done (research)" "$MINION_HOME/host/tasks/t2/brief.md" && [ "$(sed -n "s/^kind=//p" "$MINION_HOME/tasks/t2/meta")" = research ]'
check "research uses the built-in brief and summary by default without a warning" 'builtin_report t2 && ! grep -q "skill .* not found" "$T/report-default.out"'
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

# Use host skills and a separate base for repository skills.
mkdir -p "$HOME/.claude/skills/host-report" "$HOME/.agents/skills/host-report"
echo "Claude report" > "$HOME/.claude/skills/host-report/SKILL.md"
echo "Agents report" > "$HOME/.agents/skills/host-report/SKILL.md"
git -C "$T/seed" checkout -qb release
BASE_SKILLS="$T/seed/.claude/skills"
mkdir -p "$BASE_SKILLS/base-report" "$BASE_SKILLS/linked-report"
echo "Release report" > "$BASE_SKILLS/base-report/SKILL.md"
echo "Report outline" > "$BASE_SKILLS/base-report/outline.md"
ln -s ../base-report/SKILL.md "$BASE_SKILLS/linked-report/SKILL.md"
git -C "$T/seed" add .claude
git -C "$T/seed" commit -qm "Add report skills"
git -C "$T/seed" push -q "$T/origin.git" release

echo "REPORT_SKILL=host-report" >> "$MINION_HOME/config"
"$M" project add report-base "file://$T/origin.git" - release report-skill=base-report >/dev/null
"$M" project add report-off "file://$T/origin.git" report-skill=none >/dev/null
"$M" project add report-missing "file://$T/origin.git" report-skill=missing >/dev/null

spawn_report() { "$M" spawn "$1" --kind research --task "Investigate this question." "${@:2}"; }
check "report skill overrides are restricted to research tasks" '"$M" spawn rpt-bad --kind ship --project demo --task x --report-skill none 2>&1 | grep -q -- "--report-skill is only for --kind research"'
check "report skill names reject paths" 'spawn_report rpt-bad --project demo --report-skill a/../b 2>&1 | grep -q "bad report-writing skill name" && "$M" project add rpt-bad "file://$T/origin.git" report-skill=a/../b 2>&1 | grep -q "bad report-writing skill name"'
check "a missing explicit report skill refuses spawn" 'spawn_report rpt-bad --project demo --report-skill missing 2>&1 | grep -q "report-writing skill missing not found on local .*origin/main" && [ ! -e "$MINION_HOME/tasks/rpt-bad" ] && [ ! -e "$MINION_HOME/host/worktrees/rpt-bad" ]'
check "repository report skills reject symlinks" 'spawn_report rpt-bad --project report-base --report-skill linked-report 2>&1 | grep -q "must contain a regular SKILL.md and have no symlinks" && [ ! -e "$REPORT_TASKS/rpt-bad/report-skill" ]'

check "the config report skill uses the first host folder" 'spawn_report rpt-config --project demo >/dev/null && report_meta rpt-config report_skill=host-report && report_meta rpt-config report_skill_from=user && grep -qx "Claude report" "$REPORT_TASKS/rpt-config/report-skill/SKILL.md"'
"$M" done rpt-config --discard >/dev/null

check "the project report skill overrides config and comes from the fetched base with its resources" 'spawn_report rpt-project --project report-base >/dev/null && report_meta rpt-project report_skill=base-report && report_meta rpt-project report_skill_from=project && grep -qx "Release report" "$REPORT_TASKS/rpt-project/report-skill/SKILL.md" && grep -qx "Report outline" "$REPORT_TASKS/rpt-project/report-skill/outline.md"'
check "the custom brief scopes the copied skill to writing and keeps the report requirements" 'report_brief rpt-project && grep -qF "$REPORT_TASKS/rpt-project/report-skill/SKILL.md" "$REPORT_TASKS/rpt-project/brief.md" && grep -qF "Use that copy only to write the research report." "$REPORT_TASKS/rpt-project/brief.md"'
"$M" done rpt-project --discard >/dev/null

rm -r "$HOME/.claude/skills/host-report"
check "the task report skill overrides the project and can come from the agents folder" 'spawn_report rpt-flag --project report-base --report-skill host-report >/dev/null && report_meta rpt-flag report_skill=host-report && grep -qx "Agents report" "$REPORT_TASKS/rpt-flag/report-skill/SKILL.md"'
"$M" done rpt-flag --discard >/dev/null

check "none at task or project level selects the built-in report" 'spawn_report rpt-none --project report-base --report-skill none >/dev/null && spawn_report rpt-project-none --project report-off >/dev/null && builtin_report rpt-none && builtin_report rpt-project-none'
"$M" done rpt-none --discard >/dev/null
"$M" done rpt-project-none --discard >/dev/null

check "a missing project report skill warns and falls back to the built-in brief" 'spawn_report rpt-fallback --project report-missing >"$T/report-fallback.out" 2>&1 && grep -q "report-writing skill missing not found on local; using the built-in research report workflow" "$T/report-fallback.out" && builtin_report rpt-fallback'

echo "REPORT_SKILL=missing" >> "$MINION_HOME/config"
check "a missing config report skill warns and falls back to the built-in brief" 'spawn_report rpt-config-missing --project demo >"$T/report-config-missing.out" 2>&1 && grep -q "report-writing skill missing not found on local; using the built-in research report workflow" "$T/report-config-missing.out" && builtin_report rpt-config-missing'

finish
