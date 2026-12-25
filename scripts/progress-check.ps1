# auto-git-version: 3
# auto-git Stop hook (Windows / PowerShell) — progress-check
#
# The companion to autocommit.ps1: a dumb, deterministic checker that nudges
# Claude when a round changed files but left the progress files (status.md /
# progress.md) untouched. It never writes content itself — it emits
# {"decision":"block","reason":...} once so Claude (which has the context)
# updates the progress files and commits.
# Register it BEFORE autocommit.ps1 in the Stop hooks array, with an absolute
# path (`pwsh -NoProfile -File "$CLAUDE_PROJECT_DIR/.claude/hooks/progress-check.ps1"`).
# Fails open: any doubt → exit 0 silently, so it can never trap the session.
#
# Worktree-aware, like autocommit.ps1: it inspects the tree Claude is actually
# working in (the session cwd), not whatever CLAUDE_PROJECT_DIR points at.

# Read the hook input JSON from stdin.
$stdin = ""
try { $stdin = [Console]::In.ReadToEnd() } catch {}

# Never loop: if this stop already came from a blocked stop, stay quiet and
# let autocommit.ps1 snapshot whatever is left.
if ($stdin -match '"stop_hook_active"\s*:\s*true') { exit 0 }

# --- Work-tree resolution (same precedence as autocommit.ps1) ---------------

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

# Only guard auto-git projects: status.md or progress.md must exist at the tree
# root (progress.md alone = a project still on the old single-file layout).
$top = git rev-parse --show-toplevel 2>$null
if ($LASTEXITCODE -ne 0 -or -not $top) { exit 0 }
if (-not (Test-Path (Join-Path $top 'status.md')) -and
    -not (Test-Path (Join-Path $top 'progress.md'))) { exit 0 }

# Uncommitted changes (staged + unstaged + untracked, .gitignore respected).
$changes = git status --porcelain 2>$null | Out-String
if (-not $changes.Trim()) { exit 0 }

# Same content as the last auto-git snapshot → this round changed nothing; the
# leftovers are from an earlier round (or another session). Stay quiet.
$branch = git symbolic-ref -q --short HEAD 2>$null
if (-not $branch) { $branch = "detached-$(Split-Path -Leaf $top)" }
$snapTree = git rev-parse -q --verify "refs/auto-git/$branch^{tree}" 2>$null
if ($snapTree) {
    $tmpIndex = Join-Path (git rev-parse --absolute-git-dir) "auto-git-check.$PID"
    Copy-Item -LiteralPath (git rev-parse --git-path index) -Destination $tmpIndex -Force -ErrorAction SilentlyContinue
    $env:GIT_INDEX_FILE = $tmpIndex
    git add -A --ignore-errors *> $null
    $tree = git write-tree 2>$null
    Remove-Item Env:GIT_INDEX_FILE
    Remove-Item -LiteralPath $tmpIndex, "$tmpIndex.lock" -Force -ErrorAction SilentlyContinue
    if ($tree -and $tree -eq $snapTree) { exit 0 }
}

# Either progress file already touched this round → the routine was followed
# (or will be, when it is committed). Loose match on purpose: over-matching fails
# open.
if ($changes -match '(status|progress)\.md') { exit 0 }

# Changes exist but both progress files are stale → nudge Claude once, exit 0.
Write-Output '{"decision":"block","reason":"auto-git: this round changed files but neither status.md nor progress.md was updated. Before finishing: (1) rewrite status.md as a snapshot of the project NOW — sections to current truth, deleting anything completed, superseded, or fixed (history lives in progress.md and git log), (2) if this round was a meaningful node (a feature landed, a decision made, a real bug fixed, a direction changed), prepend a new dated entry to progress.md, newest at the top, without touching existing entries — trivial rounds need no entry, (3) refresh any other progress files that exist (plan.md, TODO.md, changelog), (4) commit everything with a descriptive message. If the changes are trivial or not yours (e.g. the user''s own edits), a one-line status.md touch-up and a short commit are enough. If this project has progress.md but no status.md, it is on the old single-file layout: split it now — snapshot sections into status.md, history entries stay in progress.md."}'
exit 0
