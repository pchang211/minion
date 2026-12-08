#!/usr/bin/env bash
# install.sh: first-time setup for minion, run from a clone of this repo.
#
#   1. checks the tools minion uses and prints what's missing
#   2. links bin/minion into a folder on your PATH (default ~/.local/bin)
#   3. runs `minion init`, which creates MINION_HOME (default ~/.minion) and keeps
#      any settings already there
#
# Safe to re-run: it needs no sudo, installs no packages, deletes nothing, and
# never replaces your settings or an existing `minion` that isn't its own link.
#
# usage: ./install.sh [--bin-dir <dir>]      (or MINION_BIN_DIR=<dir>)
# Exit status: 0 when the required tools are there and minion is linked, 1 otherwise.
set -u

ROOT=$(cd "$(dirname "$0")" && pwd)
SRC="$ROOT/bin/minion"
BIN_DIR=${MINION_BIN_DIR:-$HOME/.local/bin}

while [ $# -gt 0 ]; do
  case "$1" in
    --bin-dir) [ -n "${2:-}" ] || { echo "usage: ./install.sh [--bin-dir <dir>]" >&2; exit 2; }; BIN_DIR=$2; shift 2 ;;
    --bin-dir=?*) BIN_DIR=${1#--bin-dir=}; shift ;;
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option $1 (usage: ./install.sh [--bin-dir <dir>])" >&2; exit 2 ;;
  esac
done
case "$BIN_DIR" in /*) ;; *) BIN_DIR="$(pwd -P)/$BIN_DIR" ;; esac

problems=0
ok() { printf '  ok    %s\n' "$*"; }
note() { printf '  WARN  %s\n' "$*"; }
bad() { printf '  FAIL  %s\n' "$*"; problems=$((problems + 1)); }
have() { command -v "$1" >/dev/null 2>&1; }

case "$(uname -s)" in
  Darwin) pkg="brew install" ;;
  *) pkg="your package manager, e.g. sudo apt install" ;;
esac

echo "Tools"
for c in bash tmux git jq; do
  if have "$c"; then ok "$c"; else bad "$c is missing (install it with $pkg $c)"; fi
done
if have python3; then ok "python3"
else note "python3 is missing: needed for the web page and minion tui (install it with $pkg python3)"; fi
if ! have gh; then note "gh is missing: needed to open, follow and merge PRs (install it with $pkg gh, then gh auth login)"
elif gh auth status >/dev/null 2>&1; then ok "gh (logged in)"
else note "gh is not logged in: run gh auth login"; fi
agents=''
for c in claude codex; do have "$c" && agents="$agents $c"; done
if [ -n "$agents" ]; then ok "agent CLI:$agents"
else bad "no agent CLI: install Claude Code (claude) or Codex (codex) and sign in"; fi
have coder && ok "coder (optional, for remote workers on Coder workspaces)"

echo
echo "Command"
target="$BIN_DIR/minion"
if [ -L "$target" ] && [ "$(readlink "$target")" = "$SRC" ]; then
  ok "$target already links to $SRC"
elif [ -e "$target" ] || [ -L "$target" ]; then
  bad "$target already exists and is not a link to $SRC; left it alone (remove it yourself, or use --bin-dir)"
elif mkdir -p "$BIN_DIR" && ln -s "$SRC" "$target"; then
  ok "linked $target -> $SRC"
else
  bad "could not link $target (use --bin-dir to pick another folder)"
fi
case ":$PATH:" in
  *":$BIN_DIR:"*)
    found=$(command -v minion 2>/dev/null)
    if [ -n "$found" ] && [ "$found" != "$target" ]; then
      note "minion on your PATH is $found, which comes before $target"
    fi ;;
  *) note "$BIN_DIR is not on your PATH; add this to your shell profile (~/.zshrc or ~/.bashrc):"
     printf '          export PATH="%s:$PATH"\n' "$BIN_DIR" ;;
esac

echo
echo "Home"
if out=$("$SRC" init 2>&1); then ok "$out"; else bad "minion init failed: $out"; fi

echo
if [ "$problems" -gt 0 ]; then
  echo "$problems problem(s) above; fix them and run ./install.sh again."
  exit 1
fi
cat <<'EOF'
Next (see Setup in README.md):
  minion project add <name> <git url>     a repo workers may change
  minion doctor                           check this machine (and any hosts) are ready
  minion up                               start the supervisor, watcher and web page
  minion attach supervisor                talk to it (or minion tui, or open minion web --url)
EOF
