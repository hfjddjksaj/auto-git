#!/usr/bin/env bash
# auto-git Stop hook (macOS / Linux) — progress-check
#
# The companion to autocommit.sh: a dumb, deterministic checker that nudges
# Claude when a round changed files but left the progress files (status.md /
# progress.md) untouched. It never writes content itself — it emits
# {"decision":"block","reason":...} once so Claude (which has the context)
# updates the progress files and commits.
# Register it BEFORE autocommit.sh in the Stop hooks array. Fails open: any
# doubt → exit 0 silently, so it can never trap the session.
set -u

# Read the hook input JSON from stdin.
INPUT="$(cat 2>/dev/null || true)"

# Never loop: if this stop already came from a blocked stop, stay quiet and
# let autocommit.sh sweep whatever is left.
if printf '%s' "$INPUT" | grep -q '"stop_hook_active"[[:space:]]*:[[:space:]]*true'; then
  exit 0
fi

# Operate from the project root when the harness tells us where it is.
if [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then
  cd "$CLAUDE_PROJECT_DIR" 2>/dev/null || true
fi

# Only act inside a git work tree.
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0

# Only guard auto-git projects: status.md or progress.md must exist at the repo
# root (progress.md alone = a project still on the old single-file layout).
top="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
[ -n "$top" ] || exit 0
[ -f "$top/status.md" ] || [ -f "$top/progress.md" ] || exit 0

# Uncommitted changes (staged + unstaged + untracked, .gitignore respected).
changes="$(git status --porcelain 2>/dev/null)" || exit 0
[ -n "$changes" ] || exit 0

# Either progress file already touched this round → the routine was followed
# (or the sweep will include it). Loose match on purpose: over-matching fails
# open.
if printf '%s\n' "$changes" | grep -Eq '(status|progress)\.md'; then
  exit 0
fi

# Changes exist but both progress files are stale → nudge Claude once, exit 0.
cat <<'EOF'
{"decision":"block","reason":"auto-git: this round changed files but neither status.md nor progress.md was updated. Before finishing: (1) rewrite status.md as a snapshot of the project NOW — sections to current truth, deleting anything completed, superseded, or fixed (history lives in progress.md and git log), (2) if this round was a meaningful node (a feature landed, a decision made, a real bug fixed, a direction changed), prepend a new dated entry to progress.md, newest at the top, without touching existing entries — trivial rounds need no entry, (3) refresh any other progress files that exist (plan.md, TODO.md, changelog), (4) commit everything with a descriptive message. If the changes are trivial or not yours (e.g. the user's own edits), a one-line status.md touch-up and a short commit are enough. If this project has progress.md but no status.md, it is on the old single-file layout: split it now — snapshot sections into status.md, history entries stay in progress.md."}
EOF
exit 0
