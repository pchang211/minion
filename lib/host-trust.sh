# Runs ON a host (via host_run). Marks folders minion created as trusted in the
# agent's own config, so an interactive agent starts on its task instead of
# stopping at the "do you trust this folder?" dialog. --dangerously-skip-permissions
# does not skip that dialog in interactive mode, and every task worktree is new.
# Usage: <agent> <dir>...   (a git worktree also registers its main checkout,
# which is where Claude Code looks first)
agent=$1; shift
dirs=''
for d in "$@"; do
  [ -d "$d" ] || continue
  d=$(cd "$d" && pwd -P)
  dirs="$dirs
$d"
  common=$(git -C "$d" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  case "$common" in */.git) dirs="$dirs
${common%/.git}" ;; esac
done
dirs=$(printf '%s\n' "$dirs" | sed '/^$/d' | sort -u)
[ -n "$dirs" ] || exit 0

case "$agent" in
  claude)
    command -v python3 >/dev/null || { echo "python3 is needed to pre-trust folders for claude" >&2; exit 0; }
    printf '%s\n' "$dirs" | python3 -I -c '
import json, os, sys, tempfile
p = os.path.expanduser("~/.claude.json")
try:
    with open(p) as f:
        data = json.load(f)
except FileNotFoundError:
    data = {}
except ValueError:
    sys.exit("~/.claude.json is not valid JSON; not changing it")
projects = data.setdefault("projects", {})
changed = False
for d in sys.stdin.read().split("\n"):
    if not d:
        continue
    entry = projects.setdefault(d, {})
    if entry.get("hasTrustDialogAccepted") is not True:
        entry["hasTrustDialogAccepted"] = True
        changed = True
if changed:
    mode = os.stat(p).st_mode & 0o777 if os.path.exists(p) else 0o600
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(p), prefix=".claude.json.minion.")
    with os.fdopen(fd, "w") as f:
        json.dump(data, f, indent=2)
    os.chmod(tmp, mode)
    os.replace(tmp, p)
'
    ;;
  codex)
    cfg="$HOME/.codex/config.toml"
    mkdir -p "$HOME/.codex"; touch "$cfg"
    printf '%s\n' "$dirs" | while IFS= read -r d; do
      grep -qF "[projects.\"$d\"]" "$cfg" || printf '\n[projects."%s"]\ntrust_level = "trusted"\n' "$d" >> "$cfg"
    done
    ;;
esac
exit 0
