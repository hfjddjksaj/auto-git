#!/usr/bin/env bash
# auto-git-version: 2
# auto-git Stop hook (macOS / Linux — and Windows, where Claude Code runs hook
# commands through Git Bash) — autopush
#
# The optional companion to autocommit.sh. It pushes, and does nothing else:
# it never stages, never commits, and never creates a remote or an upstream.
# It pushes only when the current branch already has an upstream and is ahead of
# it, so a project with no remote configured is a silent no-op. Never
# force-pushes, never rewrites history, always exits 0.
#
# Register it AFTER autocommit.sh in the Stop hooks array, with an absolute path
# (`bash "$CLAUDE_PROJECT_DIR/.claude/hooks/autopush.sh"`). Order matters: it can
# only push what autocommit.sh has already committed.
#
# Worktree-aware, like autocommit.sh: it pushes the branch of the tree Claude is
# actually working in (the session cwd), not whatever CLAUDE_PROJECT_DIR points
# at.
set -u

# Read the hook payload from stdin (this also drains it, so nothing blocks).
INPUT="$(cat 2>/dev/null || true)"

# --- Work-tree resolution (same precedence as autocommit.sh) ----------------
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

# --- Push -------------------------------------------------------------------

# No upstream → nothing to push to. Do not create one.
git rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1 || exit 0

# Only push when we actually have commits the upstream doesn't.
ahead="$(git rev-list --count '@{u}..HEAD' 2>/dev/null || echo 0)"
if [ "${ahead:-0}" -gt 0 ]; then
  # A plain push. If the remote moved on, this fails and we stay quiet — the
  # commits remain safely local, and resolving the divergence is the user's call.
  git push >/dev/null 2>&1 || true
fi

exit 0
