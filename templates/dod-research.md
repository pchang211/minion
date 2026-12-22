# Definition of done (research)

This task produces knowledge, not a code change. Do not push, do not open a PR.

1. Investigate in the worktree: read code, run commands, reproduce. Scratch edits are fine but are thrown away.
2. Write the findings to `{{TASK_DIR}}/report.md` and write the same report as one page to `{{TASK_DIR}}/report.html`. {{REPORT_HOW}} These requirements apply with or without a skill:
   - In both Markdown and HTML, put a **Summary** section immediately after the report title. In one to three short sentences or bullets, give the answer, the strongest supporting fact where helpful, and the recommended next step if any.
   - Keep the body concise. Cite evidence with file paths and line numbers, command output, or links as appropriate. Put optional reproduction steps, logs, and exhaustive evidence below the main findings when needed.
   - Match the content, sections, and order in both files. Only presentation may differ: layout, styling, tables, inline SVG diagrams, collapsible detail. If you revise the findings, update both files.
   - Make the HTML one self-contained file: inline `<style>`, no `<script>`, no external fonts, images or stylesheets (draw any diagram as inline SVG, and describe it in words in report.md).
   - Give the HTML a `<title>` naming the question. Use headings, tables and code blocks where they help, and mark `file:line` references as `<code>`.
   - Make the HTML readable in light and dark mode (`prefers-color-scheme`) and on a narrow window.
3. Report `done: <one-line answer>`: the answer itself, in plain words the user can act on (e.g. `done: the slowdown comes from a missing database index on orders; adding it is a one-line fix`), not where you looked.
