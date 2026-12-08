# Definition of done (research)

This task produces knowledge, not a code change. Do not push, do not open a PR.

1. Investigate in the worktree: read code, run commands, reproduce. Scratch edits are fine but are thrown away.
2. Write the findings to `{{TASK_DIR}}/report.md`: lead with the answer, then the evidence (file paths with line numbers, command output, links), then open questions and a recommendation.
3. Write the same report as one page to `{{TASK_DIR}}/report.html`, for the user to read in a browser. The two files are one artifact in two formats: the user views the page and downloads the markdown, and they must say the same thing.
   - Same content: the same answer, findings, evidence, open questions and recommendation, in the same sections and the same order. Nothing in one that is missing from the other.
   - Only presentation may differ: layout, styling, tables, inline SVG diagrams, collapsible detail. If you revise the findings, update both files.
   - One self-contained file: inline `<style>`, no `<script>`, no external fonts, images or stylesheets (draw any diagram as inline SVG, and describe it in words in report.md).
   - A `<title>` naming the question; the answer first; headings, tables and code blocks where they help; `file:line` references as `<code>`.
   - Readable in light and dark mode (`prefers-color-scheme`) and on a narrow window.
4. Report `done: <one-line answer>`: the answer itself, in plain words the user can act on (e.g. `done: the slowdown comes from a missing database index on orders; adding it is a one-line fix`), not where you looked.
