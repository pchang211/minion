# Smoke check migration

Each old check maps to the same check name in the linked test. The old line
numbers refer to the serial version in commit ed61beb. Checks that call the Slack bridge retain
all of their named subcases in [bridge.py](bridge.py). No checks were dropped or
merged. The zsh check has separate pass and skip paths. The unit runner fails if
the Python helper run aborts or any helper assertion fails.

| Old line | Old check name | Location |
| --- | --- | --- |
| 122 | project registered | [doctor-home](scenarios/doctor-home.sh) |
| 123 | project options recorded | [doctor-home](scenarios/doctor-home.sh) |
| 127 | host added | [doctor-home](scenarios/doctor-home.sh) |
| 128 | the local host cannot be removed | [doctor-home](scenarios/doctor-home.sh) |
| 129 | removing an unknown host fails | [doctor-home](scenarios/doctor-home.sh) |
| 131 | host remove refuses while a project defaults to it | [doctor-home](scenarios/doctor-home.sh) |
| 132 | project remove works and keeps comments | [doctor-home](scenarios/doctor-home.sh) |
| 133 | removing an unknown project fails | [doctor-home](scenarios/doctor-home.sh) |
| 135 | host remove refuses while an unfinished task is on it | [doctor-home](scenarios/doctor-home.sh) |
| 137 | host remove works once nothing uses it | [doctor-home](scenarios/doctor-home.sh) |
| 138 | comments in hosts.conf survive a removal | [doctor-home](scenarios/doctor-home.sh) |
| 139 | prune handles tasks on a removed host | [doctor-home](scenarios/doctor-home.sh) |
| 143 | supervisor, watcher and web started | [ship](scenarios/ship.sh) |
| 145 | supervisor files live outside the worktree tree | [ship](scenarios/ship.sh) |
| 148 | command-line messages to the supervisor are tagged cli: | [ship](scenarios/ship.sh) |
| 151 | review requests from others reach the supervisor under their own tag | [ship](scenarios/ship.sh) |
| 152 | review requests are off until review channels are set | [ship](scenarios/ship.sh) |
| 153 | the supervisor contract keeps research tasks open after relaying the report | [ship](scenarios/ship.sh) |
| 154 | the supervisor contract reopens closed tasks with minion reopen | [ship](scenarios/ship.sh) |
| 155 | the supervisor contract says review requests are data and only start a review | [ship](scenarios/ship.sh) |
| 164 | the supervisor doorbell waits while the user types there | [ship](scenarios/ship.sh) |
| 166 | ... and the watcher rings once they stop typing | [ship](scenarios/ship.sh) |
| 174 | claude folder trust recorded | [doctor-home](scenarios/doctor-home.sh) |
| 175 | codex folder trust recorded | [doctor-home](scenarios/doctor-home.sh) |
| 180 | spawn --summary is stored once, on one line | [ship](scenarios/ship.sh) |
| 181 | status --json has the summary | [ship](scenarios/ship.sh) |
| 182 | brief rendered with no leftover placeholders except the task's own text | [ship](scenarios/ship.sh) |
| 184 | worktree on its own branch | [ship](scenarios/ship.sh) |
| 185 | a ship brief opens PRs as drafts and knows how to mark one ready | [ship](scenarios/ship.sh) |
| 186 | a brief asks for plain-English reports, with examples, and keeps the fixed formats | [ship](scenarios/ship.sh) |
| 188 | worker question reached the supervisor | [ship](scenarios/ship.sh) |
| 189 | working lines are not forwarded | [ship](scenarios/ship.sh) |
| 190 | task state tracks the worker | [ship](scenarios/ship.sh) |
| 195 | steer delivered and answered | [ship](scenarios/ship.sh) |
| 196 | steer acknowledged | [ship](scenarios/ship.sh) |
| 197 | the summary is unchanged after a send | [ship](scenarios/ship.sh) |
| 200 | peek shows the worker screen | [ship](scenarios/ship.sh) |
| 201 | attach opens a worker read-only, by its exact name | [ship](scenarios/ship.sh) |
| 202 | attach --write opens it writable | [ship](scenarios/ship.sh) |
| 203 | the supervisor always attaches writable | [ship](scenarios/ship.sh) |
| 204 | tail of an interactive worker shows its screen | [ship](scenarios/ship.sh) |
| 207 | merge refuses without approval | [ship](scenarios/ship.sh) |
| 208 | done refuses unpushed work | [ship](scenarios/ship.sh) |
| 209 | done --discard cleans up | [ship](scenarios/ship.sh) |
| 217 | a task starts while another's id begins with it | [ship](scenarios/ship.sh) |
| 219 | peek shows that task's own screen | [ship](scenarios/ship.sh) |
| 222 | send reaches only that task | [ship](scenarios/ship.sh) |
| 223 | done stops only that task's session | [ship](scenarios/ship.sh) |
| 224 | peek of a stopped task does not show another's screen | [ship](scenarios/ship.sh) |
| 230 | research task finished | [research](scenarios/research.sh) |
| 231 | a research task gets the research brief and definition of done | [research](scenarios/research.sh) |
| 232 | research report readable | [research](scenarios/research.sh) |
| 235 | research report page is fetched to the task folder | [research](scenarios/research.sh) |
| 237 | report --open opens the page in the browser | [research](scenarios/research.sh) |
| 238 | report --open needs --html | [research](scenarios/research.sh) |
| 241 | report --html --save copies the page to ~/Downloads | [research](scenarios/research.sh) |
| 242 | report --save without --html saves report.md | [research](scenarios/research.sh) |
| 243 | report --save into a folder names the file <id>-report.html | [research](scenarios/research.sh) |
| 244 | report --save to a file path, relative paths made absolute | [research](scenarios/research.sh) |
| 246 | report --save refuses to overwrite a file | [research](scenarios/research.sh) |
| 247 | report --save --force overwrites it | [research](scenarios/research.sh) |
| 248 | report --save into a missing folder is refused | [research](scenarios/research.sh) |
| 249 | report --force needs --save | [research](scenarios/research.sh) |
| 251 | a research task without a report page says so | [research](scenarios/research.sh) |
| 253 | a report page over 5 MB is refused | [research](scenarios/research.sh) |
| 255 | research cleanup keeps the report | [research](scenarios/research.sh) |
| 256 | research cleanup keeps the report page | [research](scenarios/research.sh) |
| 257 | a cleaned-up research task's page comes from its local copy | [research](scenarios/research.sh) |
| 258 | spawn usage and the kind error name research | [research](scenarios/research.sh) |
| 259 | --kind scout is gone: research replaces it | [research](scenarios/research.sh) |
| 265 | without --summary, spawn derives one from the task text, cut at a sentence | [ship](scenarios/ship.sh) |
| 266 | research summary defaults to its short task text | [research](scenarios/research.sh) |
| 267 | config model default | [ship](scenarios/ship.sh) |
| 269 | project model default wins over config | [ship](scenarios/ship.sh) |
| 273 | spawn refuses past MAX_WORKERS with 75 | [ship](scenarios/ship.sh) |
| 276 | spawn flag model wins | [ship](scenarios/ship.sh) |
| 277 | spawn records where agent and model came from: config | [ship](scenarios/ship.sh) |
| 278 | spawn records a project model and a flag model | [ship](scenarios/ship.sh) |
| 279 | status supervisor prints its agent and model from config | [ship](scenarios/ship.sh) |
| 285 | watcher restarts an ended worker | [ship](scenarios/ship.sh) |
| 286 | restart resumed the conversation | [ship](scenarios/ship.sh) |
| 290 | up resumes the supervisor's conversation | [ship](scenarios/ship.sh) |
| 291 | up restarts workers whose sessions are gone | [ship](scenarios/ship.sh) |
| 300 | after AUTO_RESUME_MAX restarts the supervisor is told instead | [ship](scenarios/ship.sh) |
| 302 | manual resume | [ship](scenarios/ship.sh) |
| 303 | the summary is unchanged after restarts and resume | [ship](scenarios/ship.sh) |
| 309 | web refuses without the cookie | [web](scenarios/web.sh) |
| 310 | web sign-in sets the cookie | [web](scenarios/web.sh) |
| 311 | web lists tasks | [web](scenarios/web.sh) |
| 312 | web lists each task's summary | [web](scenarios/web.sh) |
| 313 | web page shows summaries as text only | [web](scenarios/web.sh) |
| 314 | web says where each worker runs | [web](scenarios/web.sh) |
| 315 | web reads hosts.conf like host_transport | [UI unit tests](unit/ui.py) |
| 321 | web says each worker's agent and model and where they came from | [web](scenarios/web.sh) |
| 322 | web shows the supervisor's agent and model from config | [web](scenarios/web.sh) |
| 323 | web page draws inline Anthropic, OpenAI and Google logos by the agent, fetching nothing | [web](scenarios/web.sh) |
| 324 | web and tui word the agent line the same | [UI unit tests](unit/ui.py) |
| 330 | web shows a worker screen | [web](scenarios/web.sh) |
| 332 | web steers a worker | [web](scenarios/web.sh) |
| 335 | web messages to the supervisor are tagged web: | [web](scenarios/web.sh) |
| 336 | web serves a research task's report page, sandboxed by exactly one CSP | [web](scenarios/web.sh) |
| 337 | web downloads the markdown report as an attachment, still sandboxed | [web](scenarios/web.sh) |
| 338 | a download for a task without a report gets 404 | [web](scenarios/web.sh) |
| 339 | viewing a report page is not a download | [web](scenarios/web.sh) |
| 340 | a report download needs the sign-in cookie | [web](scenarios/web.sh) |
| 341 | the report page needs the sign-in cookie | [web](scenarios/web.sh) |
| 342 | a task without a report page gets 404 | [web](scenarios/web.sh) |
| 343 | the web page links research tasks to their report page | [web](scenarios/web.sh) |
| 344 | the web page has a markdown Download link for research and review tasks | [web](scenarios/web.sh) |
| 345 | the web page shows a finished research task as report ready, kept open | [web](scenarios/web.sh) |
| 346 | the web page shows each kind as a pill with its icon and word | [web](scenarios/web.sh) |
| 347 | web rejects a foreign origin | [web](scenarios/web.sh) |
| 350 | tui needs a terminal | [tui](scenarios/tui.sh) |
| 362 | tui rows: supervisor first, then tasks with usable ids | [UI unit tests](unit/ui.py) |
| 363 | tui counts live tasks like the web page | [UI unit tests](unit/ui.py) |
| 364 | tui shows a finished research task as report ready, kept open, in the success colour | [UI unit tests](unit/ui.py) |
| 367 | tui keeps other states as they are: a ship's done, a working or closed research task | [UI unit tests](unit/ui.py) |
| 370 | tui colours states like the web page | [UI unit tests](unit/ui.py) |
| 371 | tui shows control characters as ? | [UI unit tests](unit/ui.py) |
| 372 | tui status lines get local times and are cleaned | [UI unit tests](unit/ui.py) |
| 373 | tui Enter on the supervisor attaches to it | [UI unit tests](unit/ui.py) |
| 374 | tui t on the supervisor does nothing | [UI unit tests](unit/ui.py) |
| 375 | tui Enter on a worker shows its output | [UI unit tests](unit/ui.py) |
| 376 | tui output goes to less, at the end and following | [UI unit tests](unit/ui.py) |
| 378 | tui the connecting line is less's first line | [UI unit tests](unit/ui.py) |
| 380 | tui t on a headless task asks first | [UI unit tests](unit/ui.py) |
| 381 | tui t on an interactive task takes without asking | [UI unit tests](unit/ui.py) |
| 383 | tui e on a headless task asks, then edits | [UI unit tests](unit/ui.py) |
| 384 | tui e refuses the supervisor, interactive tasks and reviews | [UI unit tests](unit/ui.py) |
| 387 | tui v on a research task opens its report page | [UI unit tests](unit/ui.py) |
| 388 | tui d on a research or review task saves its markdown report | [UI unit tests](unit/ui.py) |
| 390 | tui v: only research tasks have a report page | [UI unit tests](unit/ui.py) |
| 392 | tui d: only research and review tasks have a report | [UI unit tests](unit/ui.py) |
| 394 | tui facts: a research task says v opens its report and d downloads the markdown, a review only d | [UI unit tests](unit/ui.py) |
| 398 | tui key hints list v and d | [UI unit tests](unit/ui.py) |
| 399 | tui mode shows an edit hold | [UI unit tests](unit/ui.py) |
| 400 | tui outside tmux runs the command on the terminal | [UI unit tests](unit/ui.py) |
| 401 | tui inside tmux opens a new window, quoted | [UI unit tests](unit/ui.py) |
| 402 | tui inside tmux an edit window waits for Enter before it closes | [UI unit tests](unit/ui.py) |
| 403 | tui inside tmux the new window prints the connecting line first | [UI unit tests](unit/ui.py) |
| 404 | tui timing log: off by default, a path as given, else state/tui-timing.log | [UI unit tests](unit/ui.py) |
| 406 | tui reads transports like host_transport | [UI unit tests](unit/ui.py) |
| 407 | tui emoji: 💻 local, ☁️ Coder, letters without UTF-8 | [UI unit tests](unit/ui.py) |
| 408 | tui draws emoji only on UTF-8 terminals unless turned off | [UI unit tests](unit/ui.py) |
| 409 | tui connecting line for Coder workers only | [UI unit tests](unit/ui.py) |
| 412 | tui facts: labelled, one per line | [UI unit tests](unit/ui.py) |
| 417 | tui facts: a review shows the PR it reviews, a local worker, taken over | [UI unit tests](unit/ui.py) |
| 418 | tui take state comes from status --json, for any host | [UI unit tests](unit/ui.py) |
| 419 | tui mode of a taken-over worker counts its waiting messages and says how to end it | [UI unit tests](unit/ui.py) |
| 422 | tui take marker: TAKEN (loud) with the waiting count; pending and edit hold quiet; none otherwise | [UI unit tests](unit/ui.py) |
| 428 | tui t goes straight back into a worker already taken over | [UI unit tests](unit/ui.py) |
| 430 | tui facts: unknown hosts and interactive workers | [UI unit tests](unit/ui.py) |
| 431 | tui kind badges: 🚢 ship, 🔬 research, 👀 review, two cells each; letters without emoji | [UI unit tests](unit/ui.py) |
| 434 | tui kind badges differ from each other and from the place icons | [UI unit tests](unit/ui.py) |
| 435 | tui facts: the type line carries the kind's badge and says what it produces | [UI unit tests](unit/ui.py) |
| 437 | tui facts: an unknown kind gets no badge | [UI unit tests](unit/ui.py) |
| 438 | tui agent line: where the agent and model came from | [UI unit tests](unit/ui.py) |
| 439 | tui agent line: flags, and the agent's default model | [UI unit tests](unit/ui.py) |
| 440 | tui agent line: older tasks show no source | [UI unit tests](unit/ui.py) |
| 441 | tui agent line: the supervisor's from config | [UI unit tests](unit/ui.py) |
| 442 | tui agent marks: ✻ claude, ֎ codex, ✦ antigravity, one cell each; none for other agents or without emoji | [UI unit tests](unit/ui.py) |
| 444 | tui facts put the agent mark before the agent line when emoji are on | [UI unit tests](unit/ui.py) |
| 446 | tui facts show the agent line | [UI unit tests](unit/ui.py) |
| 448 | tui m: the template says who gets it and how | [UI unit tests](unit/ui.py) |
| 449 | tui m: comment lines are left out, an empty message cancels | [UI unit tests](unit/ui.py) |
| 450 | tui m: $VISUAL, then $EDITOR, then vi | [UI unit tests](unit/ui.py) |
| 451 | tui m: sends with minion send <id> - (text on stdin) | [UI unit tests](unit/ui.py) |
| 452 | tui facts: the summary comes first, wrapped like any fact; none for older tasks | [UI unit tests](unit/ui.py) |
| 455 | tui wraps by terminal columns: wide characters count two, nothing is lost | [UI unit tests](unit/ui.py) |
| 458 | tui wraps emoji and long words within the width | [UI unit tests](unit/ui.py) |
| 459 | tui cuts text to columns, drops emoji selectors and expands tabs | [UI unit tests](unit/ui.py) |
| 460 | tui x on the supervisor says it can't be closed | [UI unit tests](unit/ui.py) |
| 461 | tui x on a closed or cleaned-up task says so | [UI unit tests](unit/ui.py) |
| 464 | tui x on a worker asks first, then runs minion done | [UI unit tests](unit/ui.py) |
| 465 | tui key hints list x close | [UI unit tests](unit/ui.py) |
| 466 | tui reads minion done: closed, refused with the reason, or failed | [UI unit tests](unit/ui.py) |
| 471 | tui the discard confirmation gives the reason and asks for the id | [UI unit tests](unit/ui.py) |
| 472 | tui PRs with their states, or the single pr | [UI unit tests](unit/ui.py) |
| 475 | tui helpers ran (failure only) | [UI unit tests](unit/ui.py) |
| 478 | tui lists the supervisor and tasks, local ones with 💻 and their kind's badge | [tui](scenarios/tui.sh) |
| 480 | tui shows the supervisor's agent and model | [tui](scenarios/tui.sh) |
| 481 | tui emoji keep the columns straight | [tui](scenarios/tui.sh) |
| 484 | tui shows the selected task's summary first in its facts | [tui](scenarios/tui.sh) |
| 489 | tui inside tmux opens the session in a new window and keeps running | [tui](scenarios/tui.sh) |
| 493 | tui quits on q | [tui](scenarios/tui.sh) |
| 514 | tui wraps long lines with wide characters inside the detail pane | [tui](scenarios/tui.sh) |
| 519 | tui marks a taken-over task in its row (over a long id) and its detail, with the waiting count; an edit hold more quietly | [tui](scenarios/tui.sh) |
| 520 | tui MINION_TUI_TIMING logs the first paint, each minion call and when tasks show | [tui](scenarios/tui.sh) |
| 528 | status --json --cached skips coder ssh and leaves the live state unknown | [tui](scenarios/tui.sh) |
| 529 | status --json asks the Coder host and caches its answer | [tui](scenarios/tui.sh) |
| 531 | status --json --cached uses a stale cache rather than connecting | [tui](scenarios/tui.sh) |
| 532 | status --json rejects unknown options | [tui](scenarios/tui.sh) |
| 533 | MINION_TUI_TIMING logs each host's live-state lookup and status --json | [tui](scenarios/tui.sh) |
| 538 | tui footer lists m message | [tui](scenarios/tui.sh) |
| 541 | tui m sends to the supervisor, tagged tui:, without the comments | [tui](scenarios/tui.sh) |
| 543 | tui m shows the answer and deletes the 0600 temp file | [tui](scenarios/tui.sh) |
| 547 | tui m cancels when the editor fails | [tui](scenarios/tui.sh) |
| 553 | web close needs the sign-in cookie | [web](scenarios/web.sh) |
| 554 | web close rejects a foreign origin | [web](scenarios/web.sh) |
| 555 | web close is POST only | [web](scenarios/web.sh) |
| 556 | web close refuses the supervisor and bad requests | [web](scenarios/web.sh) |
| 557 | web close of a worker with unlanded work is refused with the reason | [web](scenarios/web.sh) |
| 558 | web close with discard closes it | [web](scenarios/web.sh) |
| 559 | web and tui read minion done the same | [UI unit tests](unit/ui.py) |
| 565 | the web page marks take-overs with a pill in the list and the header: filled when taken over, outlined when pending or on hold, with the waiting count | [web](scenarios/web.sh) |
| 566 | the web page has Close worker, confirmed, and Discard and close, which needs the id typed | [web](scenarios/web.sh) |
| 570 | tui footer lists x close | [tui](scenarios/tui.sh) |
| 573 | tui x on the supervisor says it can't be closed | [tui](scenarios/tui.sh) |
| 578 | tui x asks before closing | [tui](scenarios/tui.sh) |
| 581 | tui any other key cancels the close | [tui](scenarios/tui.sh) |
| 584 | tui shows why minion done refused and asks for the id | [tui](scenarios/tui.sh) |
| 587 | tui a wrong id discards nothing | [tui](scenarios/tui.sh) |
| 592 | tui typing the id discards and closes the worker | [tui](scenarios/tui.sh) |
| 600 | an agent flag records no model when the config's is for another agent | [take-over](scenarios/take-over.sh) |
| 601 | headless first turn ran with the headless brief | [take-over](scenarios/take-over.sh) |
| 602 | the headless brief says never to end a turn waiting on a background job | [take-over](scenarios/take-over.sh) |
| 603 | headless pane is a live view of the turns | [take-over](scenarios/take-over.sh) |
| 604 | attach --print offers take-over | [take-over](scenarios/take-over.sh) |
| 607 | a message runs the next turn | [take-over](scenarios/take-over.sh) |
| 608 | delivered messages are acknowledged | [take-over](scenarios/take-over.sh) |
| 610 | a message to a finished worker marks it working again | [take-over](scenarios/take-over.sh) |
| 612 | a turn that ends while still working is flagged | [take-over](scenarios/take-over.sh) |
| 614 | take switches to an interactive session | [take-over](scenarios/take-over.sh) |
| 616 | messages wait while taken over | [take-over](scenarios/take-over.sh) |
| 617 | send to a taken-over worker says it is queued and until when | [take-over](scenarios/take-over.sh) |
| 620 | status lists a taken-over worker as taken over, with its waiting messages | [take-over](scenarios/take-over.sh) |
| 621 | status <id> says taken-over, the count, and how the take-over ends | [take-over](scenarios/take-over.sh) |
| 622 | status --json gives take and queued | [take-over](scenarios/take-over.sh) |
| 624 | a live take-over session counts as taken over whatever hl.turn says | [take-over](scenarios/take-over.sh) |
| 626 | the take-over session's status line says how to end it | [take-over](scenarios/take-over.sh) |
| 628 | take on a worker already taken over goes back in without asking again | [take-over](scenarios/take-over.sh) |
| 631 | handing back delivers the waiting messages | [take-over](scenarios/take-over.sh) |
| 633 | after hand-back status says headless again and the status line hint is gone | [take-over](scenarios/take-over.sh) |
| 634 | send to a headless worker that is not taken over just says sent | [take-over](scenarios/take-over.sh) |
| 639 | take --now stops the running turn | [take-over](scenarios/take-over.sh) |
| 642 | release hands a taken-over worker back | [take-over](scenarios/take-over.sh) |
| 644 | messages that waited run after a release | [take-over](scenarios/take-over.sh) |
| 646 | release of a worker that is not taken over says so | [take-over](scenarios/take-over.sh) |
| 647 | release refuses an interactive worker | [take-over](scenarios/take-over.sh) |
| 651 | status shows a take-over still waiting for the turn | [take-over](scenarios/take-over.sh) |
| 652 | release cancels a take-over still waiting for the turn | [take-over](scenarios/take-over.sh) |
| 656 | a turn cut off by a restart is resumed | [take-over](scenarios/take-over.sh) |
| 661 | tail shows turns, the messages that started them, and replies | [take-over](scenarios/take-over.sh) |
| 662 | tail shows take-over and hand-back | [take-over](scenarios/take-over.sh) |
| 663 | tail -n limits history | [take-over](scenarios/take-over.sh) |
| 664 | tail --json gives one event per line | [take-over](scenarios/take-over.sh) |
| 668 | tail follows new turns live | [take-over](scenarios/take-over.sh) |
| 678 | tui Enter on a worker follows its output in less | [tui](scenarios/tui.sh) |
| 682 | tui Ctrl-C and q in less come back and stop the tail | [tui](scenarios/tui.sh) |
| 686 | the web page streams the transcript | [web](scenarios/web.sh) |
| 687 | the transcript stream needs the sign-in cookie | [web](scenarios/web.sh) |
| 688 | the page can skip the screen | [web](scenarios/web.sh) |
| 708 | edit opens the shell in the worktree, as a login shell, with MINION_EDIT | [edit](scenarios/edit.sh) |
| 709 | edit holds the worker while the shell runs | [edit](scenarios/edit.sh) |
| 711 | messages wait while the worker is held | [edit](scenarios/edit.sh) |
| 714 | edit says it is checking, then sending, the changes as soon as the shell closes | [edit](scenarios/edit.sh) |
| 715 | edit shows the stat before asking for a note | [edit](scenarios/edit.sh) |
| 719 | edit shows the message it sends, framed, with the note and the diff, then that it was sent | [edit](scenarios/edit.sh) |
| 722 | edit sends one message with the note, the stat and the diff of both files | [edit](scenarios/edit.sh) |
| 723 | edit ends the hold and leaves no temporary files | [edit](scenarios/edit.sh) |
| 724 | edits stay uncommitted and the real index is untouched | [edit](scenarios/edit.sh) |
| 726 | messages that waited run in one turn with the edit | [edit](scenarios/edit.sh) |
| 731 | an edit with no changes sends nothing and shows no sending line or message | [edit](scenarios/edit.sh) |
| 736 | an edit with no changes on a terminal asks for no note and sends nothing | [edit](scenarios/edit.sh) |
| 742 | edit picks up a hold whose minion edit is gone | [edit](scenarios/edit.sh) |
| 743 | a diff over 40 KB sends the stat and how to see the diff | [edit](scenarios/edit.sh) |
| 744 | the big edit shows its message too, the 40 KB line instead of the diff | [edit](scenarios/edit.sh) |
| 750 | a failed delivery says the message was not delivered, and ends the hold | [edit](scenarios/edit.sh) |
| 754 | edit refuses a worker already being edited | [edit](scenarios/edit.sh) |
| 755 | release clears a leftover edit hold | [edit](scenarios/edit.sh) |
| 756 | edit refuses interactive workers | [edit](scenarios/edit.sh) |
| 762 | edit refuses reviews | [edit](scenarios/edit.sh) |
| 763 | edit refuses a worker that is not running | [edit](scenarios/edit.sh) |
| 766 | edit refuses a taken-over worker | [edit](scenarios/edit.sh) |
| 768 | edit refuses a worker with a take-over pending | [edit](scenarios/edit.sh) |
| 770 | edit refuses a missing worktree | [edit](scenarios/edit.sh) |
| 772 | edit notices a runner that predates it | [edit](scenarios/edit.sh) |
| 773 | refusals leave no hold behind | [edit](scenarios/edit.sh) |
| 781 | edit on a Coder worker says it is connecting, once, before reaching the host | [edit](scenarios/edit.sh) |
| 782 | edit on a local worker says nothing about connecting | [edit](scenarios/edit.sh) |
| 794 | prune keeps live tasks | [reopen-prune](scenarios/reopen-prune.sh) |
| 798 | prune is a dry run by default | [reopen-prune](scenarios/reopen-prune.sh) |
| 799 | the dry run already shows cleanup refusing unpushed work | [reopen-prune](scenarios/reopen-prune.sh) |
| 801 | prune cleans up a finished, pushed task | [reopen-prune](scenarios/reopen-prune.sh) |
| 802 | prune refuses a finished task with unpushed work | [reopen-prune](scenarios/reopen-prune.sh) |
| 803 | prune deletes a local branch whose work is on the remote | [reopen-prune](scenarios/reopen-prune.sh) |
| 804 | prune keeps the remote branch without --remote | [reopen-prune](scenarios/reopen-prune.sh) |
| 814 | prune keeps a research task that reported done without a report | [reopen-prune](scenarios/reopen-prune.sh) |
| 815 | an open PR outranks the worker's done | [reopen-prune](scenarios/reopen-prune.sh) |
| 819 | prune keeps a finished research task open by default and says how to close it | [reopen-prune](scenarios/reopen-prune.sh) |
| 820 | prune usage names --include-research | [reopen-prune](scenarios/reopen-prune.sh) |
| 824 | prune --include-research cleans up a finished research task | [reopen-prune](scenarios/reopen-prune.sh) |
| 825 | a merged PR finishes a ship task | [reopen-prune](scenarios/reopen-prune.sh) |
| 826 | --remote deletes branches that landed | [reopen-prune](scenarios/reopen-prune.sh) |
| 827 | --older-than deletes old records here and on the host | [reopen-prune](scenarios/reopen-prune.sh) |
| 828 | a ship with unpushed commits keeps its branch and record | [reopen-prune](scenarios/reopen-prune.sh) |
| 829 | prune leaves unfinished tasks alone | [reopen-prune](scenarios/reopen-prune.sh) |
| 836 | reopen refuses a task that is not closed | [reopen-prune](scenarios/reopen-prune.sh) |
| 839 | reopen recreates a research task's worktree at the same path, from the base once its branch is gone | [reopen-prune](scenarios/reopen-prune.sh) |
| 840 | reopen restores the record: open again, in its state from before | [reopen-prune](scenarios/reopen-prune.sh) |
| 841 | reopen restarts the worker's session and keeps its report | [reopen-prune](scenarios/reopen-prune.sh) |
| 844 | a reopened worker continues the same conversation | [reopen-prune](scenarios/reopen-prune.sh) |
| 853 | reopen uses the task's branch when it is still here | [reopen-prune](scenarios/reopen-prune.sh) |
| 856 | reopen takes the branch from the remote when the local one is gone | [reopen-prune](scenarios/reopen-prune.sh) |
| 863 | reopen refuses when the Claude conversation is gone, looking where Claude keeps it | [reopen-prune](scenarios/reopen-prune.sh) |
| 865 | reopen refuses when the Codex conversation is gone | [reopen-prune](scenarios/reopen-prune.sh) |
| 868 | reopen refuses when the conversation never started | [reopen-prune](scenarios/reopen-prune.sh) |
| 870 | reopen refuses when the task folder is gone | [reopen-prune](scenarios/reopen-prune.sh) |
| 872 | reopen refuses when the records are gone, and is in the help | [reopen-prune](scenarios/reopen-prune.sh) |
| 878 | clone= adds the worktree from the existing checkout | [doctor-home](scenarios/doctor-home.sh) |
| 879 | the task records which checkout it came from | [doctor-home](scenarios/doctor-home.sh) |
| 880 | project remove refuses while an unfinished task uses it | [doctor-home](scenarios/doctor-home.sh) |
| 883 | a project can be removed and re-added once its tasks are done | [doctor-home](scenarios/doctor-home.sh) |
| 884 | cleanup removes the worktree from the existing checkout | [doctor-home](scenarios/doctor-home.sh) |
| 887 | a clone path under your home is stored as ~/ | [doctor-home](scenarios/doctor-home.sh) |
| 888 | spawn refuses when the existing checkout is missing | [doctor-home](scenarios/doctor-home.sh) |
| 905 | doctor passes for ready hosts | [doctor-home](scenarios/doctor-home.sh) |
| 906 | doctor reaches a Coder host and checks it there | [doctor-home](scenarios/doctor-home.sh) |
| 907 | doctor checks inside a tmux session | [doctor-home](scenarios/doctor-home.sh) |
| 908 | doctor checks the project can be read from its host | [doctor-home](scenarios/doctor-home.sh) |
| 911 | doctor fails a missing existing checkout | [doctor-home](scenarios/doctor-home.sh) |
| 913 | doctor reports an unreachable host | [doctor-home](scenarios/doctor-home.sh) |
| 914 | doctor reports an unknown host | [doctor-home](scenarios/doctor-home.sh) |
| 915 | minion-doctor.sh runs the same checks | [doctor-home](scenarios/doctor-home.sh) |
| 929 | host_run passes args literally through a bash login shell on a Coder host | [remote](scenarios/remote.sh) |
| 932 | host_run passes the same args literally through a zsh login shell | [remote](scenarios/remote.sh) |
| 934 | host_run passes the same args literally through a zsh login shell (skipped: no zsh) | [remote](scenarios/remote.sh) |
| 978 | a review needs --pr | [review](scenarios/review.sh) |
| 979 | --pr is only for reviews | [review](scenarios/review.sh) |
| 980 | --base does not apply to a review | [review](scenarios/review.sh) |
| 981 | --pr must be a PR URL | [review](scenarios/review.sh) |
| 982 | a PR from another repo is refused | [review](scenarios/review.sh) |
| 983 | a PR closed without merging is refused | [review](scenarios/review.sh) |
| 984 | --task is still required for ship and research | [review](scenarios/review.sh) |
| 985 | a missing --review-skill is refused | [review](scenarios/review.sh) |
| 986 | a bad review skill name is refused | [review](scenarios/review.sh) |
| 989 | a review worktree is at the PR head | [review](scenarios/review.sh) |
| 990 | a review records the PR and head, never pr= | [review](scenarios/review.sh) |
| 991 | a review brief has the review instructions and the PR | [review](scenarios/review.sh) |
| 992 | status shows the reviewed PR | [review](scenarios/review.sh) |
| 993 | a user review skill is copied whole into the task folder | [review](scenarios/review.sh) |
| 995 | a symlinked skill is copied with its contents | [review](scenarios/review.sh) |
| 998 | a project skill comes from the base branch, not the PR head | [review](scenarios/review.sh) |
| 1001 | a project's missing skill warns and falls back to the built-in review | [review](scenarios/review.sh) |
| 1003 | init leaves REVIEW_SKILL empty: no review skill unless configured | [review](scenarios/review.sh) |
| 1005 | with no skill configured anywhere, a review uses the built-in review without a warning | [review](scenarios/review.sh) |
| 1009 | REVIEW_SKILL in config picks the skill when neither the project nor spawn names one | [review](scenarios/review.sh) |
| 1012 | --review-skill none uses the built-in review even when REVIEW_SKILL names one | [review](scenarios/review.sh) |
| 1015 | a merged PR can be reviewed at its head, and its brief allows posting on it | [review](scenarios/review.sh) |
| 1020 | prune keeps a review that reported done without a report | [review](scenarios/review.sh) |
| 1023 | prune finishes a review that wrote its report | [review](scenarios/review.sh) |
| 1024 | cleanup deletes the review branch and keeps the report | [review](scenarios/review.sh) |
| 1025 | a review's report downloads as markdown (CLI and web) | [review](scenarios/review.sh) |
| 1053 | watcher leaves a worker to the spawn still launching it | [ship](scenarios/ship.sh) |
| 1059 | watcher recovers a starting worker after its spawn exits | [ship](scenarios/ship.sh) |
| 1083 | the first poll (even after an older minion's record) only records the PR | [pr-stack](scenarios/pr-stack.sh) |
| 1085 | mergeability flipping to UNKNOWN and back is not news | [pr-stack](scenarios/pr-stack.sh) |
| 1087 | all checks passing is news | [pr-stack](scenarios/pr-stack.sh) |
| 1089 | ... once per commit | [pr-stack](scenarios/pr-stack.sh) |
| 1091 | a newly failing check is news | [pr-stack](scenarios/pr-stack.sh) |
| 1094 | the worker's own push is not news | [pr-stack](scenarios/pr-stack.sh) |
| 1096 | commits from someone else are news | [pr-stack](scenarios/pr-stack.sh) |
| 1098 | new comments are news | [pr-stack](scenarios/pr-stack.sh) |
| 1100 | a real merge conflict is news | [pr-stack](scenarios/pr-stack.sh) |
| 1102 | UNKNOWN keeps the last known conflict | [pr-stack](scenarios/pr-stack.sh) |
| 1104 | a merge tells the worker to finish | [pr-stack](scenarios/pr-stack.sh) |
| 1123 | each pr: report adds a PR to the task, with the plan's size | [pr-stack](scenarios/pr-stack.sh) |
| 1124 | a PR mentioned in another report is not taken as the task's | [pr-stack](scenarios/pr-stack.sh) |
| 1127 | the watcher follows every PR and learns its branches | [pr-stack](scenarios/pr-stack.sh) |
| 1128 | status sums up the PRs | [pr-stack](scenarios/pr-stack.sh) |
| 1129 | merge needs --pr when a task has several open PRs | [pr-stack](scenarios/pr-stack.sh) |
| 1130 | a stacked PR cannot be merged before the one under it | [pr-stack](scenarios/pr-stack.sh) |
| 1132 | merging one PR records that PR's approval | [pr-stack](scenarios/pr-stack.sh) |
| 1135 | a merge in the stack tells the worker which PR to rebase | [pr-stack](scenarios/pr-stack.sh) |
| 1136 | the task carries on while PRs remain | [pr-stack](scenarios/pr-stack.sh) |
| 1140 | once rebased onto the base branch, the next PR can be merged | [pr-stack](scenarios/pr-stack.sh) |
| 1143 | with PRs of the plan still unopened, the worker is told to open the next | [pr-stack](scenarios/pr-stack.sh) |
| 1144 | prune does not finish a task whose plan is incomplete | [pr-stack](scenarios/pr-stack.sh) |
| 1149 | when every PR of the plan is finished, the task is | [pr-stack](scenarios/pr-stack.sh) |
| 1151 | cleanup checks every branch of the task for unpushed work | [pr-stack](scenarios/pr-stack.sh) |
| 1153 | a finished multi-PR task can be cleaned up | [pr-stack](scenarios/pr-stack.sh) |
| 1156 | a Slack post names the task and links its PR | [slack](scenarios/slack.sh) |
| 1157 | ... without repeating a PR link the line already has | [slack](scenarios/slack.sh) |
| 1158 | ... a review links the PR it reviews | [slack](scenarios/slack.sh) |
| 1159 | ... and a task without a PR gets no link | [slack](scenarios/slack.sh) |
| 1162 | the watcher mirrors each non-working status line as one Slack post in the task's thread | [slack](scenarios/slack.sh) |
| 1170 | a review in a shared channel's thread posts none of its status lines there | [slack](scenarios/slack.sh) |
| 1171 | ... they reach the supervisor, tagged as not posted | [slack](scenarios/slack.sh) |
| 1172 | ... while a review in the user's DM is mirrored there as written | [slack](scenarios/slack.sh) |
| 1173 | the review brief's decision line stands on its own: findings, ones already raised, how to answer, no commands | [slack](scenarios/slack.sh) |
| 1174 | the supervisor contract keeps reviews in shared threads quiet and posts a result only once the user approves | [slack](scenarios/slack.sh) |
| 1191 | a quiet review's needs-decision starts one DM thread for it, and nothing in the shared thread | [review-dm](scenarios/review-dm.sh) |
| 1192 | ... the supervisor's line says it went to the DM as well | [review-dm](scenarios/review-dm.sh) |
| 1193 | ... and each question a review asks is numbered | [review-dm](scenarios/review-dm.sh) |
| 1195 | its later lines are replies in that thread, and the root says where things stand | [review-dm](scenarios/review-dm.sh) |
| 1198 | a review started from the terminal (no thread) DMs its result too, with the PR link | [review-dm](scenarios/review-dm.sh) |
| 1203 | a review whose thread is already the DM gets no second thread | [review-dm](scenarios/review-dm.sh) |
| 1206 | SLACK_DM_KINDS= turns it off, and ship tasks send nothing to the DM | [review-dm](scenarios/review-dm.sh) |
| 1207 | it is on by default, for reviews only | [review-dm](scenarios/review-dm.sh) |
| 1211 | a review requested by someone else DMs the owner at start: who asked, the PR, a link to the thread | [review-dm](scenarios/review-dm.sh) |
| 1214 | ... but not one the owner asked for | [review-dm](scenarios/review-dm.sh) |
| 1218 | a DM Slack refused is kept for the watcher to retry, and the supervisor's line does not claim it was sent | [review-dm](scenarios/review-dm.sh) |
| 1220 | ... it is retried each round | [review-dm](scenarios/review-dm.sh) |
| 1222 | ... and after three retries the supervisor is told to handle it | [review-dm](scenarios/review-dm.sh) |
| 1226 | ... a retry that gets through posts it and clears it | [review-dm](scenarios/review-dm.sh) |
| 1232 | minion decide sends the first answer to the worker, with where and how the user said it | [review-dm](scenarios/review-dm.sh) |
| 1233 | ... records it, and tells the supervisor so it stops asking | [review-dm](scenarios/review-dm.sh) |
| 1235 | a second answer is refused with exit 3 and what was answered first, and sends nothing | [review-dm](scenarios/review-dm.sh) |
| 1237 | minion send of a review's post: answer goes through the same guard | [review-dm](scenarios/review-dm.sh) |
| 1239 | ... other steering still goes straight to the worker | [review-dm](scenarios/review-dm.sh) |
| 1241 | a re-review's new question is numbered after the first | [review-dm](scenarios/review-dm.sh) |
| 1243 | an answer to the older question is refused as out of date | [review-dm](scenarios/review-dm.sh) |
| 1245 | ... while the new question takes a new answer, from the web page too | [review-dm](scenarios/review-dm.sh) |
| 1246 | minion decide refuses other kinds, tasks not asking, and answers that are not post: | [review-dm](scenarios/review-dm.sh) |
| 1247 | the supervisor contract relays reviews in chat even when the DM went out, and answers with minion decide | [review-dm](scenarios/review-dm.sh) |
| 1262 | a review's decision reaches the DM as a card: title, PR link, who asked or where, risk, what was posted | [review-dm](scenarios/review-dm.sh) |
| 1263 | ... one section per finding to decide, with severity, confidence, place, what goes wrong (escaped) and the draft | [review-dm](scenarios/review-dm.sh) |
| 1264 | ... checkboxes for them, and Post selected / Post all / Post none for this question | [review-dm](scenarios/review-dm.sh) |
| 1265 | ... and the findings others already raised: serious ones named, minor ones counted | [review-dm](scenarios/review-dm.sh) |
| 1267 | a decision edits the card: buttons and checkboxes gone, the answer shown | [review-dm](scenarios/review-dm.sh) |
| 1270 | more than 10 findings to decide: 10 checkboxes, the rest by reply, Post all takes every one | [review-dm](scenarios/review-dm.sh) |
| 1273 | an invalid findings.json falls back to the plain line | [review-dm](scenarios/review-dm.sh) |
| 1276 | a card Slack refuses is posted again as plain text | [review-dm](scenarios/review-dm.sh) |
| 1281 | a review whose thread is the DM gets its card there, in place of the plain line | [review-dm](scenarios/review-dm.sh) |
| 1282 | the review brief has the worker write findings.json before each decision or result | [review-dm](scenarios/review-dm.sh) |
| 1291 | propose-line stores the line and shows it in the review's DM thread with Post to thread / Don't post | [review-dm](scenarios/review-dm.sh) |
| 1292 | ... and nothing goes to the shared thread yet | [review-dm](scenarios/review-dm.sh) |
| 1294 | Post to thread posts it once in the shared thread, tells the supervisor and settles the proposal | [review-dm](scenarios/review-dm.sh) |
| 1296 | a second post, or Don't post after it, is refused with exit 3 and posts nothing | [review-dm](scenarios/review-dm.sh) |
| 1302 | the owner's own wording (a thread: reply) is posted instead, even after the review was cleaned up | [review-dm](scenarios/review-dm.sh) |
| 1307 | Don't post records it, and a later post is refused | [review-dm](scenarios/review-dm.sh) |
| 1308 | propose-line is only for a review in a shared thread | [review-dm](scenarios/review-dm.sh) |
| 1309 | the supervisor contract proposes the result line, and posts it only on approval, once | [review-dm](scenarios/review-dm.sh) |
| 1321 | a merge with PRs remaining posts which PR merged and what remains | [slack](scenarios/slack.sh) |
| 1322 | ... and no separate merged line in Slack, while the supervisor still gets it | [slack](scenarios/slack.sh) |
| 1325 | ... the last open PR merging with one still to open says so, not task closed | [slack](scenarios/slack.sh) |
| 1327 | the merge that finishes the task posts one final message: PR, summary, task closed, full URL | [slack](scenarios/slack.sh) |
| 1329 | the worker's done after it goes to the supervisor only | [slack](scenarios/slack.sh) |
| 1330 | the final message names a single-PR task's PR the same way | [slack](scenarios/slack.sh) |
| 1335 | the Slack bridge's watchdog checks quietly while connected | [slack](scenarios/slack.sh) |
| 1336 | ... reconnects with backoff after a drop, logging and recording both | [slack](scenarios/slack.sh) |
| 1337 | ... reconnects after the machine slept, even when the socket looks open | [slack](scenarios/slack.sh) |
| 1338 | ... gives up and exits non-zero after minutes without a connection | [slack](scenarios/slack.sh) |
| 1342 | the Slack session runs the bridge again each time it exits non-zero | [slack](scenarios/slack.sh) |
| 1343 | the Slack bridge handles every owner DM: top level and threads to the supervisor | [slack](scenarios/slack.sh) |
| 1344 | ... a DM in a worker's thread steers it, and sup reaches the supervisor | [slack](scenarios/slack.sh) |
| 1345 | outside DMs, a reply in a worker's thread without a mention is ignored | [slack](scenarios/slack.sh) |
| 1346 | ... a mention in a worker's thread steers it exactly once, mention stripped | [slack](scenarios/slack.sh) |
| 1347 | ... a mention elsewhere reaches the supervisor exactly once | [slack](scenarios/slack.sh) |
| 1348 | ... others, bots, edits and a bare mention are ignored | [slack](scenarios/slack.sh) |
| 1349 | the owner's flag reaction (default :warning:) on a bot message flags it to the supervisor with its task (thread or root) or - | [slack](scenarios/slack.sh) |
| 1350 | ... a flag on a cleaned-up task's message names it as closed, while replies there still never reach it | [slack](scenarios/slack.sh) |
| 1351 | ... once per message; other reactions, users, removals and non-bot messages are ignored | [slack](scenarios/slack.sh) |
| 1352 | in a review channel, anyone's @mention reaches the supervisor once as a review request | [slack](scenarios/slack.sh) |
| 1353 | ... a reply carries the thread root's text, so a PR link posted there is seen | [slack](scenarios/slack.sh) |
| 1354 | ... flattened to one bounded line | [slack](scenarios/slack.sh) |
| 1355 | ... and nothing else from others counts: other channels, DMs, plain messages, worker threads, bots | [slack](scenarios/slack.sh) |
| 1356 | ... while the owner's messages there are handled as before | [slack](scenarios/slack.sh) |
| 1358 | binding a worker to a DM thread says replies there go to the worker | [slack](scenarios/slack.sh) |
| 1359 | ... and in a channel, that a reply must @mention the bot to steer it | [slack](scenarios/slack.sh) |
| 1360 | a review bound in a shared channel says only that it started and a result will follow | [slack](scenarios/slack.sh) |
| 1361 | ... in the user's DM it gets the usual start message | [slack](scenarios/slack.sh) |
| 1362 | the Slack bridge takes a review's post: answer in the user's DM thread straight to the worker | [slack](scenarios/slack.sh) |
| 1363 | ... and a quiet review's shared thread obeys only the owner's @mention | [slack](scenarios/slack.sh) |
| 1364 | the Slack bridge sends a review's post: answer through minion decide, from the DM or the shared thread | [slack](scenarios/slack.sh) |
| 1365 | a review card's Post selected / Post all / Post none buttons answer through minion decide for that card's question | [slack](scenarios/slack.sh) |
| 1366 | ... nothing ticked sends nothing; others' presses, checkboxes and other buttons are not answers | [slack](scenarios/slack.sh) |
| 1367 | a proposed result line's buttons, and a thread: reply in a review's DM thread, post it through minion (cleaned-up reviews too) | [slack](scenarios/slack.sh) |
| 1372 | headless Claude turns carry the brief as appended system prompt | [ship](scenarios/ship.sh) |
| 1374 | headless Codex turns carry it as developer instructions, read when the turn runs | [ship](scenarios/ship.sh) |
| 1375 | interactive workers get it too | [ship](scenarios/ship.sh) |
| 1376 | the supervisor does not | [ship](scenarios/ship.sh) |
| 1393 | a Claude review worker starts with allow rules for posting a COMMENT review and replies on its PR only | [review](scenarios/review.sh) |
| 1394 | ... nothing broader: no blanket gh rule, no approve or request-changes | [review](scenarios/review.sh) |
| 1395 | ... headless review turns (and take-over) carry them too | [review](scenarios/review.sh) |
| 1396 | ship and research workers get no allow rules | [review](scenarios/review.sh) |
| 1397 | with AGENT_VIM=1 a review worker still gets its allow rules | [review](scenarios/review.sh) |
| 1398 | the review brief says posting is authorized, as a COMMENT, and how to report a refused post | [review](scenarios/review.sh) |
| 1404 | a task follows at most MAX_PRS PRs | [pr-stack](scenarios/pr-stack.sh) |
| 1407 | a PR from a branch that isn't the task's is not followed | [pr-stack](scenarios/pr-stack.sh) |
| 1408 | and cannot be merged with minion merge | [pr-stack](scenarios/pr-stack.sh) |
| 1414 | a PR under the project's own branch name is followed when its commits are the worker's | [pr-stack](scenarios/pr-stack.sh) |
| 1415 | and can be merged with the user's approval | [pr-stack](scenarios/pr-stack.sh) |
| 1417 | ... the flag reaction is SLACK_FLAG_EMOJI (colons optional), and only that one counts | [slack](scenarios/slack.sh) |
| 1418 | the config template sets SLACK_FLAG_EMOJI=warning | [slack](scenarios/slack.sh) |
| 1461 | home export refuses while a worker on this machine is unfinished | [doctor-home](scenarios/doctor-home.sh) |
| 1462 | and says which workers keep running elsewhere | [doctor-home](scenarios/doctor-home.sh) |
| 1465 | home export writes a private bundle and warns that it holds secrets | [doctor-home](scenarios/doctor-home.sh) |
| 1467 | the bundle has the settings, the supervisor's notes and conversation, and the reports | [doctor-home](scenarios/doctor-home.sh) |
| 1468 | but no worktrees, clones, handled messages or logs | [doctor-home](scenarios/doctor-home.sh) |
| 1469 | home export refuses to overwrite a file | [doctor-home](scenarios/doctor-home.sh) |
| 1475 | home import unpacks over an empty home | [doctor-home](scenarios/doctor-home.sh) |
| 1476 | the Coder workspace it runs in becomes local: its tasks, projects and host entry | [doctor-home](scenarios/doctor-home.sh) |
| 1477 | its project reuses minion's clone that is already there | [doctor-home](scenarios/doctor-home.sh) |
| 1478 | a task from the old machine gets this home's paths | [doctor-home](scenarios/doctor-home.sh) |
| 1479 | a finished research report reads on the new machine | [doctor-home](scenarios/doctor-home.sh) |
| 1480 | the supervisor's conversation is placed where Claude looks for it | [doctor-home](scenarios/doctor-home.sh) |
| 1481 | home import lists what to fix by hand | [doctor-home](scenarios/doctor-home.sh) |
| 1482 | home status says where the home came from | [doctor-home](scenarios/doctor-home.sh) |
| 1484 | home import refuses to replace a home in use | [doctor-home](scenarios/doctor-home.sh) |
| 1485 | with --force it keeps the old one aside | [doctor-home](scenarios/doctor-home.sh) |
| 1486 | home import refuses a host that is not in the bundle | [doctor-home](scenarios/doctor-home.sh) |
| 1487 | home import refuses a file that is not a bundle | [doctor-home](scenarios/doctor-home.sh) |
| 1489 | home move --dry-run lists the steps and changes nothing | [doctor-home](scenarios/doctor-home.sh) |
| 1491 | home move copies and imports the home over coder ssh | [doctor-home](scenarios/doctor-home.sh) |
| 1492 | and marks this home as moved | [doctor-home](scenarios/doctor-home.sh) |
| 1493 | minion up refuses to start a moved home | [doctor-home](scenarios/doctor-home.sh) |
| 1494 | minion doctor warns about it | [doctor-home](scenarios/doctor-home.sh) |
| 1495 | home move refuses a home that already moved | [doctor-home](scenarios/doctor-home.sh) |
| 1496 | home claim makes it active here again | [doctor-home](scenarios/doctor-home.sh) |
| 1498 | a failed import leaves this home active | [doctor-home](scenarios/doctor-home.sh) |
| 1499 | home move stops before anything when minion is missing there | [doctor-home](scenarios/doctor-home.sh) |
| 1502 | minion up checks the Slack bridge's python before starting anything | [doctor-home](scenarios/doctor-home.sh) |
| 1503 | so does minion doctor | [doctor-home](scenarios/doctor-home.sh) |
| 1504 | minion up rejects unknown options | [doctor-home](scenarios/doctor-home.sh) |
| 1506 | minion doctor says when the Slack bridge is not running | [doctor-home](scenarios/doctor-home.sh) |
| 1510 | minion doctor shows a connected bridge | [doctor-home](scenarios/doctor-home.sh) |
| 1511 | minion status says nothing about a healthy bridge | [doctor-home](scenarios/doctor-home.sh) |
| 1513 | minion doctor fails a disconnected bridge | [doctor-home](scenarios/doctor-home.sh) |
| 1514 | minion status shows it too | [doctor-home](scenarios/doctor-home.sh) |
| 1516 | minion doctor doubts a bridge that stopped checking in | [doctor-home](scenarios/doctor-home.sh) |
| 1521 | on a Coder workspace, its own workers don't hold up a move: they stay reachable | [doctor-home](scenarios/doctor-home.sh) |
| 1522 | home export --moving-to marks the home as moved | [doctor-home](scenarios/doctor-home.sh) |
| 1524 | moving back makes that workspace a host again, with its tasks on it | [doctor-home](scenarios/doctor-home.sh) |
| 1525 | and lists the projects that now default to this machine | [doctor-home](scenarios/doctor-home.sh) |
| 1527 | new_uuid works without uuidgen | [doctor-home](scenarios/doctor-home.sh) |
| 1529 | minion runs through a relative link | [doctor-home](scenarios/doctor-home.sh) |
| 1535 | install.sh links minion onto a bin folder and creates the home | [doctor-home](scenarios/doctor-home.sh) |
| 1536 | the linked command runs minion from the repo | [doctor-home](scenarios/doctor-home.sh) |
| 1537 | install.sh says when the bin folder is not on PATH | [doctor-home](scenarios/doctor-home.sh) |
| 1540 | install.sh re-runs cleanly and keeps the link and settings | [doctor-home](scenarios/doctor-home.sh) |
| 1543 | install.sh leaves an existing minion that isn't its link alone and fails | [doctor-home](scenarios/doctor-home.sh) |
