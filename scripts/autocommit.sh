#!/usr/bin/env bash
# auto-git-version: 2
# auto-git Stop hook (macOS / Linux — and Windows, where Claude Code runs hook
# commands through Git Bash).
#
# Commits any uncommitted changes as a safety net. That is all it does: it does
# NOT push. Pushing is a separate, separately-approved hook (autopush.sh), so
# that a project can have the local safety net without anything ever leaving the
# machine. Never rewrites history. Always exits 0 so it can never block Claude.
#
# Worktree-aware: it commits the tree Claude is *actually working in*. Inside a
# git worktree the session's cwd is the worktree while CLAUDE_PROJECT_DIR still
# points at the main checkout — so cwd wins, and CLAUDE_PROJECT_DIR is only the
# last-resort fallback. Register this hook with an absolute path
# (`bash "$CLAUDE_PROJECT_DIR/.claude/hooks/autocommit.sh"`); a relative path is
# resolved against the session cwd and breaks the moment that isn't the main
# checkout.
set -u

# Read the hook payload from stdin (this also drains it, so nothing blocks).
INPUT="$(cat 2>/dev/null || true)"

# --- Work-tree resolution ---------------------------------------------------
# Kept verbatim in every auto-git hook rather than sourced from a shared file:
# a hook that silently dies because one helper path failed to resolve is worse
# than a few duplicated lines.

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

# --- Commit -----------------------------------------------------------------

# Stage everything. git add -A respects .gitignore, so ignored files stay out —
# including .claude/worktrees/, which must never be committed into the main
# checkout (it would land there as a phantom gitlink).
git add -A >/dev/null 2>&1

# `git diff --cached --quiet` exits 0 when nothing is staged, non-zero when
# there are staged changes — so a non-zero status means there is something to commit.
if ! git diff --cached --quiet 2>/dev/null; then
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  git commit -q -m "chore: auto-commit (safety net) ${ts}" >/dev/null 2>&1
fi

exit 0
