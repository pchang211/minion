---
name: write-pull-request
description: Write and open a GitHub pull request for a verified change. Use when asked to open a PR or selected as the PR-writing skill for a Minion ship task.
---

# Write a pull request

1. Confirm the head and target branches from the task. Read the diff against the target branch, including only the current part for a stacked PR. Follow the repository's title conventions, use fewer than 80 characters where practical, and omit emoji.
2. Write a short description of what changed, why it matters, and how you verified it. Include any failed or skipped checks relevant to reviewers. Follow the task's required headers for a PR series. Omit Codex session links.
3. Once the head branch is pushed and the task authorizes opening the PR, check whether that head already has an open PR to the target. Reuse it if present. Otherwise save the description to a temporary file and run `gh pr create --draft --base "$base" --head "$head" --title "$title" --body-file "$body_file"` with the confirmed values. Use a ready-for-review PR only if the task explicitly requests one.
4. Verify the PR URL and head, base, and draft status with `gh pr view`. In Minion, report the full URL using the brief's `pr:` format and follow its approval and babysitting rules.
