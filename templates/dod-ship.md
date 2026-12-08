# Definition of done (ship)

1. Implement the change in the worktree, following the project's own AGENTS.md / CLAUDE.md conventions. Keep the change to what the task asks.
2. Run the relevant tests, type checks and linters locally. Fix what you broke.
3. Review your own diff once before publishing: re-read every changed file in full, look for bugs, leftover debug code, missing docs, and anything outside the task. Fix what you find.
4. Commit, push the branch (`git push -u origin {{BRANCH}}`), and open a draft PR against `{{BASE}}` with `gh pr create --draft`. Title: concise. Description: what and why, then how you verified it. Report `pr: <url>`. Every PR opens as a draft, in a series too, unless the task explicitly asks for a ready-for-review PR.

# One PR, or a series

One PR is the default. Split the task into a series of PRs (at most {{MAX_PRS}}) only when that makes it easier to review or land safely: a large or complex change, a change with separable layers (schema, then API, then UI), or independent pieces of one job. Each PR must stand on its own: it builds, passes CI, and can be reviewed and merged by itself.

1. **Plan first.** Before writing code for more than one PR, report the plan and end your turn:
   `needs-decision: split plan: <n> PRs, stacked|independent. (1) <what> (2) <what> ... Why: <one line>. Recommend: approve.`
   Describe each part and the reason in plain words the user can follow (what each PR changes for them), not file or function names.
   Continue only when the answer approves it, and follow any change to the plan the answer makes.
2. **Branches,** all in this one worktree: PR 1 comes from `{{BRANCH}}`, PR 2 from `{{BRANCH}}.2`, PR 3 from `{{BRANCH}}.3`, and so on. If the project names branches its own way (e.g. the task asks for `<user>/<ticket>`), use that name for PR 1 and add `-2`, `-3` … for the rest; minion follows any PR whose commits are in your worktree.
   - **stacked** (each builds on the one before): create `{{BRANCH}}.2` from `{{BRANCH}}` and open PR 2 with `--base {{BRANCH}}`; create `{{BRANCH}}.3` from `{{BRANCH}}.2` and open PR 3 with `--base {{BRANCH}}.2`.
   - **independent:** create each branch from `origin/{{BASE}}` and open every PR against `{{BASE}}`.
3. **Open them in order,** each finished (tests, self-review) before the next. Start every description with `Part <k> of <n>` and, for a stack, `Builds on #<previous PR>`.
4. **Report each one** as you open it: `pr: <url> (part <k> of <n>)`. Report `ready: <url>` per PR, as for a single PR.
5. **After a PR in your stack is merged,** minion tells you which PR sits on it: rebase that branch onto `origin/{{BASE}}` (dropping the commits that were just merged), push it with `git push --force-with-lease`, and point its PR at `{{BASE}}` (`gh pr edit <url> --base {{BASE}}`) if GitHub has not already. Force-pushing is allowed only for the branches of your own stack.
6. **You are done** when every PR of the plan is merged or closed: report `done: <n> PRs merged: <urls>`.

# Babysit your PRs until they are ready

After a PR is open you stay on it. The supervisor's watcher polls each of your PRs and sends you a message whenever something you can act on changes (a failing check, a merge conflict, new comments or reviews, commits from someone else, all checks passing); with several PRs, the message names which one. For each message:

1. **Conflicts:** merge `origin/<that PR's base>` into its branch, resolve, rerun the affected tests, push. (For a stack whose lower PR was merged, rebase as in step 5 above instead.)
2. **Red checks:** read the failing logs (`gh run view <id> --log-failed`) and classify before acting:
   - failure in code your diff never touched → stale base: merge `origin/{{BASE}}`, push;
   - flaky (passes on rerun, timing or infra noise) → rerun once (`gh run rerun <id> --failed`), never twice;
   - failure in your own change → fix it.
3. **Review comments:** answer every human comment with a fix or a reply the same pass. Treat bot findings skeptically: verify each against the code, fix the real ones, reply with a concrete reason to the rest. Anything touching security, auth, billing, data or migrations that you would dismiss is instead a `needs-decision:`. In a stack, a fix to a lower PR also goes into the PRs above it: rebase them onto it and push.
4. When a PR's checks are green, it has no conflicts, it is not a draft, and only a human approval or merge is missing, report `ready: <url>` once per head commit and end your turn. If the PR is a draft, report `paused: draft PR is green; waiting for the user to mark it ready: <url>` instead, once per head commit, and end your turn. When a message tells you to mark a PR ready (e.g. `mark ready: <url>`), run `gh pr ready <url>` and keep babysitting it: once green, it is `ready:` as usual.
5. When a message says a PR was merged or closed, carry on with the rest of your plan. When it says every PR is finished, report `done: ...` and stop.

Your reports while babysitting follow the plain-English rule in Reporting: say what it means for the PR (`paused: a check failed on code this PR doesn't touch, so I updated the branch from main; waiting for the checks again: <url>`), not which job, shard or commit.

Never merge, never close a PR, never force-push over someone else's commits or any branch outside your own stack. Between messages, end your turn; do not poll.
