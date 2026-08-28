# auto-git-version: 2
# auto-git Stop hook (Windows / PowerShell) — autopush
#
# The optional companion to autocommit.ps1. It pushes, and does nothing else:
# it never stages, never commits, and never creates a remote or an upstream.
# It pushes only when the current branch already has an upstream and is ahead of
# it, so a project with no remote configured is a silent no-op. Never
# force-pushes, never rewrites history, always exits 0.
#
# Register it AFTER autocommit.ps1 in the Stop hooks array, with an absolute path
# (`pwsh -NoProfile -File "$CLAUDE_PROJECT_DIR/.claude/hooks/autopush.ps1"`).
# Order matters: it can only push what autocommit.ps1 has already committed.
#
# Worktree-aware, like autocommit.ps1: it pushes the branch of the tree Claude is
# actually working in (the session cwd), not whatever CLAUDE_PROJECT_DIR points
# at.

# Read the hook payload from stdin (this also drains it, so nothing blocks).
$stdin = ""
try { $stdin = [Console]::In.ReadToEnd() } catch {}

# --- Work-tree resolution (same precedence as autocommit.ps1) ---------------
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

# --- Push -------------------------------------------------------------------

# No upstream → nothing to push to. Do not create one.
git rev-parse --abbrev-ref --symbolic-full-name '@{u}' *> $null
if ($LASTEXITCODE -ne 0) { exit 0 }

# Only push when we actually have commits the upstream doesn't.
$ahead = git rev-list --count '@{u}..HEAD' 2>$null
if ($LASTEXITCODE -eq 0 -and [int]$ahead -gt 0) {
    # A plain push. If the remote moved on, this fails and we stay quiet — the
    # commits remain safely local, and resolving the divergence is the user's call.
    git push *> $null
}

exit 0
