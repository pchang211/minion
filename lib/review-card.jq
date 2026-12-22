# A review's Slack card (Block Kit blocks), from the worker's findings.json.
# Args: $id (task), $st (needs-decision|done), $seq (dm_seq), $pr (review_pr),
# $open (whether a decision is unanswered), $approval (watcher outcome),
# $report (1 for the private report workflow),
# $origin (mrkdwn: who asked or where it started; minion's own text).
# Everything from findings.json is PR-derived and untrusted: it is escaped for
# mrkdwn, and only github.com URLs become links.
def esc: tostring | gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub(">"; "&gt;");
def cut($n): tostring | if length > $n then .[0:$n - 1] + "…" else . end;
def gh: if type == "string" and test("^https://github\\.com/[^\\s<>|]+$") then . else null end;
def str: if . == null then "" else tostring end;
def section: {type: "section", text: {type: "mrkdwn", text: .}};
def finding: "*#\(.n) \(.sev | esc)* · `\(.where | str | esc | cut(200))` — \(.what | str | esc | cut(450))";
def more($total; $shown):
  if $total > $shown then
    ["\($total - $shown) more in the full review report." | section]
  else [] end;
def ref: ($pr | capture("github\\.com/(?<r>[^/]+/[^/]+)/pull/(?<n>[0-9]+)") | "\(.r)#\(.n)") // $pr;

[.findings[] | select(.action == "decide")] as $ask
| [.findings[] | select(.action == "already_raised")] as $raised
| [$raised[] | select(.sev == "HIGH" or .sev == "MEDIUM")] as $big
| ([.posted[]? | .findings | length] | add // 0) as $np
| [.posted[]? | .url | gh | select(. != null)] as $urls
| ($report == "1" and $st == "done") as $result_report
| ($open and ($ask | length) > 0) as $asking
| $ask[0:10] as $boxes
| ($pr | gh) as $prlink
| [
    {type: "header", text: {type: "plain_text", text: ("Review: " + (.title | str | if . == "" then ref else . end)) | cut(150)}},
    {type: "context", elements: [{type: "mrkdwn", text: (
      (if $prlink then "<\($prlink)|\(ref | esc)>" else (ref | esc) end)
      + (if (.author | str) != "" then " · by \(.author | esc)" else "" end)
      + " · " + $origin)}]},
    {type: "section", text: {type: "mrkdwn", text: (
      (if $result_report and (.summary | str) != "" then "\(.summary | esc | cut(700))\n" else "" end)
      + "*Risk: \(.risk | esc)*"
      + (if (.risk_reason | str) != "" then " — \(.risk_reason | esc | cut(500))" else "" end)
      + "\n"
      + (if $np > 0 then "Posted \($np) comment(s)" + (if ($urls | length) > 0 and ($result_report | not) then ": " + ($urls | map("<\(.)|review>") | join(", ")) else "" end)
         elif $st == "done" and ($open | not) then "No comments posted"
         else "Nothing posted yet" end))}}
  ]
+ (if $result_report then
    .findings as $all
    | [.posted[]? as $review | ($review.url | gh) as $url
       | $review.findings[] as $n
       | ($all[] | select(.n == $n)) as $f
       | (if $url then "<\($url)|GitHub review> · " else "" end) + ($f | finding)] as $posted
    | ([$all[] | select(.action == "report_only" or .action == "already_raised")]
      | sort_by(.blocking != true, .n)
      | map(finding
          + (if .blocking == true then " _(unresolved blocker)_" else "" end)
          + (if .action == "already_raised" then " _(already raised by \(.raised_by | str | esc | cut(100)))_" else "" end))) as $private
    | ($posted[:12] | map(section)) + more($np; ($posted[:12] | length))
      + (if ($private | length) > 0 then ["*Private findings*" | section]
         + ($private[:12] | map(section)) + more(($private | length); 12) else [] end)
  else [] end)
+ (if $approval == "" then [] else
    [(($approval | capture("^(?<label>.+) (?<url>https://github\\.com/[^\\s<>|]+)$")) // {label: $approval}) as $result
      | {type: "context", elements: [{type: "mrkdwn", text:
        (($result.label | esc) + (if $result.url then " · <\($result.url)|View approval>" else "" end))}]}]
  end)
+ (if $asking then
    [{type: "divider"}, {type: "section", text: {type: "mrkdwn", text: "*Your call (\($ask | length))*"}}]
    + [$boxes[] | {type: "section", text: {type: "mrkdwn", text: (
        "*#\(.n) \(.sev | esc)* · \(.conf | str | esc) confidence · `\(.where | str | esc)`\n\(.what | str | esc | cut(300))"
        + (if (.comment | str) != "" then "\n> Draft: " + (.comment | str | gsub("\n"; " ") | esc | cut(500)) else "" end)) | cut(2900)}}]
    + [{type: "actions", block_id: "pick", elements: [{type: "checkboxes", action_id: "minion_pick",
         options: [$boxes[] | {text: {type: "plain_text", text: "#\(.n)"}, value: "\(.n)"}]}]},
       {type: "actions", block_id: "answer", elements: [
         {type: "button", style: "primary", text: {type: "plain_text", text: "Post selected"}, action_id: "minion_post_selected", value: "\($id):\($seq)"},
         {type: "button", text: {type: "plain_text", text: "Post all"}, action_id: "minion_post_all", value: "\($id):\($seq):\($ask | map(.n | tostring) | join(","))"},
         {type: "button", text: {type: "plain_text", text: "Post none"}, action_id: "minion_post_none", value: "\($id):\($seq)"}]}]
    + (if ($ask | length) > 10 then [{type: "context", elements: [{type: "mrkdwn", text: "+\(($ask | length) - 10) more: reply with their numbers"}]}] else [] end)
  else [] end)
+ (if ($raised | length) > 0 and ($result_report | not) then
    [{type: "divider"}, {type: "context", elements: [{type: "mrkdwn", text: (
      "Already raised by others: "
      + ([$big[] | "#\(.n) \(.sev | esc) `\(.where | str | esc)`: \(.what | str | esc | cut(200)) (raised by \(.raised_by | str | esc))"]
         + (if ($raised | length) > ($big | length) then ["+\(($raised | length) - ($big | length)) minor"] else [] end) | join(" · "))) | cut(2900)}]}]
  else [] end)
+ (if $asking then [{type: "context", block_id: "hint", elements: [{type: "mrkdwn",
    text: "Reply in this thread with `post: 1,3` (add edits like `post: 3 (text: …)`) or `post: none`. Other replies here reach the review."}]}] else [] end)
+ [{type: "context", block_id: "footer", elements: [{type: "mrkdwn", text: "task \($id)"}]}]
