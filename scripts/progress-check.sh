#!/usr/bin/env bash
# auto-git-version: 3
# auto-git Stop hook (macOS / Linux — and Windows, where Claude Code runs hook
# commands through Git Bash) — progress-check
#
# The companion to autocommit.sh: a dumb, deterministic checker that nudges
# Claude when a round changed files but left the progress files (status.md /
# progress.md) untouched. It never writes content itself — it emits
# {"decision":"block","reason":...} once so Claude (which has the context)
# updates the progress files and commits.
# Register it BEFORE autocommit.sh in the Stop hooks array, with an absolute
# path (`bash "$CLAUDE_PROJECT_DIR/.claude/hooks/progress-check.sh"`). Fails
# open: any doubt → exit 0 silently, so it can never trap the session.
#
# Worktree-aware, like autocommit.sh: it inspects the tree Claude is actually
# working in (the session cwd), not whatever CLAUDE_PROJECT_DIR points at.
set -u

# Read the hook input JSON from stdin.
INPUT="$(cat 2>/dev/null || true)"

# Never loop: if this stop already came from a blocked stop, stay quiet and
# let autocommit.sh snapshot whatever is left.
if printf '%s' "$INPUT" | grep -q '"stop_hook_active"[[:space:]]*:[[:space:]]*true'; then
  exit 0
fi

# --- Work-tree resolution (same precedence as autocommit.sh) ----------------

# Extract the "cwd" field from the hook payload — the session's working
# directory, which is the authoritative answer to "where is Claude working?".
json_cwd() {
  local s="$1" v
  case "$s" in *'"cwd"'*) ;; *) return 1 ;; esac
  v="${s#*\"cwd\"}"   # drop everything up to the key
  v="${v#*\"}"        # drop the ": and land on the value
  v="${v%%\"*}"       # keep the value
  [ -n "$v" ] || return 1
  v="${v//\\\\/\\}"   # JSON unescape: \\ -> \
  v="${v//\\\//\/}"   # JSON unescape: \/ -> /
  # A Windows path arrives with backslashes; forward slashes work everywhere.
  case "$v" in [A-Za-z]:*) v="${v//\\//}" ;; esac
  printf '%s' "$v"
}

# First candidate that is a real directory inside a git work tree wins.
pick_work_tree() {
  local cand
  for cand in "$@"; do
    [ -n "$cand" ] || continue
    [ -d "$cand" ] || continue
    if ( cd "$cand" 2>/dev/null && git rev-parse --is-inside-work-tree >/dev/null 2>&1 ); then
      printf '%s' "$cand"
      return 0
    fi
  done
  return 1
}

hook_cwd="$(json_cwd "$INPUT" 2>/dev/null || true)"
work_dir="$(pick_work_tree "$hook_cwd" "$PWD" "${CLAUDE_PROJECT_DIR:-}")" || exit 0
cd "$work_dir" 2>/dev/null || exit 0

# --- The check --------------------------------------------------------------

# Only guard auto-git projects: status.md or progress.md must exist at the tree
# root (progress.md alone = a project still on the old single-file layout).
top="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
[ -n "$top" ] || exit 0
[ -f "$top/status.md" ] || [ -f "$top/progress.md" ] || exit 0

# Uncommitted changes (staged + unstaged + untracked, .gitignore respected).
changes="$(git status --porcelain 2>/dev/null)" || exit 0
[ -n "$changes" ] || exit 0

# Same content as the last auto-git snapshot → this round changed nothing; the
# leftovers are from an earlier round (or another session). Stay quiet.
snapshot="refs/auto-git/$(git symbolic-ref -q --short HEAD 2>/dev/null || printf 'detached-%s' "$(basename "$top")")"
if git rev-parse -q --verify "$snapshot" >/dev/null 2>&1; then
  tmp_index="$(git rev-parse --absolute-git-dir)/auto-git-check.$$"
  cp "$(git rev-parse --git-path index)" "$tmp_index" 2>/dev/null
  GIT_INDEX_FILE="$tmp_index" git add -A --ignore-errors >/dev/null 2>&1
  tree="$(GIT_INDEX_FILE="$tmp_index" git write-tree 2>/dev/null || true)"
  rm -f "$tmp_index" "$tmp_index.lock"
  [ -n "$tree" ] && [ "$tree" = "$(git rev-parse -q --verify "$snapshot^{tree}")" ] && exit 0
fi

# Either progress file already touched this round → the routine was followed
# (or will be, when it is committed). Loose match on purpose: over-matching fails
# open.
if printf '%s\n' "$changes" | grep -Eq '(status|progress)\.md'; then
  exit 0
fi

# Changes exist but both progress files are stale → nudge Claude once, exit 0.
cat <<'EOF'
{"decision":"block","reason":"auto-git: this round changed files but neither status.md nor progress.md was updated. Before finishing: (1) rewrite status.md as a snapshot of the project NOW — sections to current truth, deleting anything completed, superseded, or fixed (history lives in progress.md and git log), (2) if this round was a meaningful node (a feature landed, a decision made, a real bug fixed, a direction changed), prepend a new dated entry to progress.md, newest at the top, without touching existing entries — trivial rounds need no entry, (3) refresh any other progress files that exist (plan.md, TODO.md, changelog), (4) commit everything with a descriptive message. If the changes are trivial or not yours (e.g. the user's own edits), a one-line status.md touch-up and a short commit are enough. If this project has progress.md but no status.md, it is on the old single-file layout: split it now — snapshot sections into status.md, history entries stay in progress.md."}
EOF
exit 0
