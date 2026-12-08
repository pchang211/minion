Read the PR: `gh pr view {{PR_URL}} --json title,body,author,baseRefName,headRefOid,files,additions,deletions,isDraft`, `gh pr diff {{PR_URL}}`, and `git diff origin/{{BASE}}...HEAD` in the worktree (not for a merged PR; see above), plus full files and callers wherever a hunk is not enough. Hold the PR to the project's `AGENTS.md` / `CLAUDE.md`. Focus areas, in order:

1. Correctness: does it do what it says; edge cases; error handling.
2. Security: auth, scoping, injection, secrets, untrusted input.
3. Tests: do they test the change; would they fail without it.
4. Complexity: is it bigger or more tangled than needed; could it be split.
5. Project rules: the conventions in its `AGENTS.md` / `CLAUDE.md`.
