# auto-git-version: 2
# auto-git Stop hook (Windows / PowerShell)
#
# Commits any uncommitted changes as a safety net. That is all it does: it does
# NOT push. Pushing is a separate, separately-approved hook (autopush.ps1), so
# that a project can have the local safety net without anything ever leaving the
# machine. Never rewrites history. Always exits 0 so it can never block Claude.
#
# Worktree-aware: it commits the tree Claude is *actually working in*. Inside a
# git worktree the session's cwd is the worktree while CLAUDE_PROJECT_DIR still
# points at the main checkout — so cwd wins, and CLAUDE_PROJECT_DIR is only the
# last-resort fallback. Register this hook with an absolute path
# (`pwsh -NoProfile -File "$CLAUDE_PROJECT_DIR/.claude/hooks/autocommit.ps1"`);
# a relative path is resolved against the session cwd and breaks the moment that
# isn't the main checkout.

# Read the hook payload from stdin (this also drains it, so nothing blocks).
$stdin = ""
try { $stdin = [Console]::In.ReadToEnd() } catch {}

# --- Work-tree resolution ---------------------------------------------------
# Kept verbatim in every auto-git hook rather than dot-sourced from a shared
# file: a hook that silently dies because one helper path failed to resolve is
# worse than a few duplicated lines.

# The payload's "cwd" is the session's working directory — the authoritative
# answer to "where is Claude working?" (the worktree, when it is in one).
$hookCwd = $null
if ($stdin) { try { $hookCwd = ($stdin | ConvertFrom-Json).cwd } catch { $hookCwd = $null } }

$candidates = @()
foreach ($c in @($hookCwd, (Get-Location).Path, $env:CLAUDE_PROJECT_DIR)) {
    if ($c -and ($candidates -notcontains $c)) { $candidates += $c }
}

# First candidate that is a real directory inside a git work tree wins.
$workDir = $null
foreach ($c in $candidates) {
    if (-not (Test-Path -LiteralPath $c -PathType Container)) { continue }
    try { Set-Location -LiteralPath $c -ErrorAction Stop } catch { continue }
    git rev-parse --is-inside-work-tree *> $null
    if ($LASTEXITCODE -eq 0) { $workDir = $c; break }
}
if (-not $workDir) { exit 0 }

# --- Commit -----------------------------------------------------------------

# Stage everything. git add -A respects .gitignore, so ignored files stay out —
# including .claude/worktrees/, which must never be committed into the main
# checkout (it would land there as a phantom gitlink).
git add -A *> $null

# `git diff --cached --quiet` exits 0 when nothing is staged, non-zero when
# there are staged changes — so non-zero here means "there is something to commit".
git diff --cached --quiet *> $null
if ($LASTEXITCODE -ne 0) {
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    git commit -q -m "chore: auto-commit (safety net) $ts" *> $null
}

exit 0
