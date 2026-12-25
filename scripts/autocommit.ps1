# auto-git-version: 3
# auto-git Stop hook (Windows / PowerShell)
#
# Saves whatever is uncommitted at the end of a round as a snapshot commit on
# refs/auto-git/<branch>. It never touches the branch, the index or the working
# tree, and it never pushes: half-finished work is recoverable without ending up
# in the project's history or on a remote. Commits on the branch are Claude's
# job. Always exits 0 so it can never block Claude.
#
#   list:     git log -g --format='%gd %cd %s' refs/auto-git/<branch>
#   restore:  git restore --source='refs/auto-git/<branch>@{0}' -- <path>
#
# Older snapshots live in that ref's reflog, so git's own gc drops them after
# about 30 days.
#
# Worktree-aware: it snapshots the tree Claude is *actually working in*. Inside a
# git worktree the session's cwd is the worktree while CLAUDE_PROJECT_DIR still
# points at the main checkout — so cwd wins, and CLAUDE_PROJECT_DIR is only the
# last-resort fallback. Register this hook with an absolute path
# (`pwsh -NoProfile -File "$CLAUDE_PROJECT_DIR/.claude/hooks/autocommit.ps1"`);
# a relative path is resolved against the session cwd and breaks the moment that
# isn't the main checkout.

# Paths and titles are UTF-8; the Windows console default (GBK) garbles them.
$utf8 = [System.Text.UTF8Encoding]::new($false)
try { [Console]::OutputEncoding = $utf8 } catch {}

# Read the hook payload from stdin (this also drains it, so nothing blocks).
$payload = $null
try {
    $reader = [System.IO.StreamReader]::new([Console]::OpenStandardInput(), $utf8)
    $payload = $reader.ReadToEnd() | ConvertFrom-Json
} catch {}

# --- Work-tree resolution ---------------------------------------------------
# Kept verbatim in every auto-git hook rather than dot-sourced from a shared
# file: a hook that silently dies because one helper path failed to resolve is
# worse than a few duplicated lines.

# The payload's "cwd" is the session's working directory — the authoritative
# answer to "where is Claude working?" (the worktree, when it is in one).
$candidates = @()
foreach ($c in @($payload.cwd, (Get-Location).Path, $env:CLAUDE_PROJECT_DIR)) {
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

# --- Snapshot ---------------------------------------------------------------

if (-not (git status --porcelain 2>$null)) { exit 0 }

$gitDir = git rev-parse --absolute-git-dir 2>$null
$top = git rev-parse --show-toplevel 2>$null
if (-not $gitDir -or -not $top) { exit 0 }
$tmpIndex = Join-Path $gitDir "auto-git-index.$PID"
$msgFile = Join-Path $gitDir "auto-git-msg.$PID"

try {
    # Stage into a throwaway copy of the index, so whatever is really staged (and
    # an unresolved merge) stays exactly as it is. .gitignore is respected.
    $realIndex = git rev-parse --git-path index 2>$null
    if ($realIndex -and (Test-Path -LiteralPath $realIndex)) {
        Copy-Item -LiteralPath $realIndex -Destination $tmpIndex -Force
    }
    $env:GIT_INDEX_FILE = $tmpIndex
    git add -A --ignore-errors *> $null
    $tree = git write-tree 2>$null
    Remove-Item Env:GIT_INDEX_FILE
    if (-not $tree) { exit 0 }

    $head = git rev-parse -q --verify HEAD 2>$null
    $branch = git symbolic-ref -q --short HEAD 2>$null
    if (-not $branch) { $branch = "detached-$(Split-Path -Leaf $top)" }
    $ref = "refs/auto-git/$branch"

    # Nothing new: same content as HEAD, or as the last snapshot on this HEAD.
    if ($head -and $tree -eq (git rev-parse -q --verify "$head^{tree}" 2>$null)) { exit 0 }
    if ($tree -eq (git rev-parse -q --verify "$ref^{tree}" 2>$null) -and
        $head -eq (git rev-parse -q --verify "$ref^1" 2>$null)) { exit 0 }

    # --- Message ------------------------------------------------------------
    # Which model at which effort, which project, which step. Model and effort
    # come from the hook payload (the transcript is the fallback); the step comes
    # from the session's title and the first line of the last reply. Codex sends
    # the model but not the effort or a title: those are in its transcript and
    # session index.

    $commonDir = (Resolve-Path -LiteralPath (git rev-parse --git-common-dir 2>$null)).Path
    $project = if ((Split-Path -Leaf $commonDir) -eq '.git') {
        Split-Path -Leaf (Split-Path -Parent $commonDir)   # a worktree reports its main repo
    } else { Split-Path -Leaf $top }

    $title = ''
    $last = [string]$payload.last_assistant_message
    $model = if ($payload.model.id) { [string]$payload.model.id } else { [string]$payload.model }
    $effort = if ($payload.effort.level) { [string]$payload.effort.level } else { [string]$payload.effort }
    if ($payload.transcript_path -and (Test-Path -LiteralPath $payload.transcript_path)) {
        try {
            # Only the tail: these files get large.
            $fs = [System.IO.File]::Open($payload.transcript_path, 'Open', 'Read', 'ReadWrite')
            $max = 4000000
            if ($fs.Length -gt $max) { [void]$fs.Seek(-$max, 'End') }
            $lines = [System.IO.StreamReader]::new($fs, $utf8).ReadToEnd().Split("`n")
            $fs.Dispose()
            for ($i = $lines.Length - 1; $i -ge 0 -and (-not $title -or -not $last -or -not $model); $i--) {
                $l = $lines[$i]
                if (-not $title -and $l -match '"type":"(ai|custom)-title"') {
                    try { $d = $l | ConvertFrom-Json } catch { continue }
                    $title = if ($d.customTitle) { $d.customTitle } else { [string]$d.aiTitle }
                } elseif (-not $effort -and $l -match '"type":"(turn_context|configuration_update)"') {   # Codex
                    try { $d = $l | ConvertFrom-Json } catch { continue }
                    $effort = if ($d.payload.effort) { [string]$d.payload.effort } else { [string]$d.payload.reasoning.effort }
                } elseif ((-not $last -or -not $model) -and $l.Contains('"type":"assistant"')) {
                    try { $d = $l | ConvertFrom-Json } catch { continue }
                    if ($d.isSidechain) { continue }
                    if (-not $model -and $d.message.model -and $d.message.model -notlike '<*') {
                        $model = [string]$d.message.model
                        if (-not $effort) { $effort = [string]$d.effort }
                    }
                    if ($last) { continue }
                    foreach ($p in $d.message.content) {
                        if ($p.type -eq 'text' -and "$($p.text)".Trim()) { $last = $p.text }
                    }
                }
            }
        } catch {}
    }
    # Codex keeps titles in <codex home>/session_index.jsonl; the newest line wins.
    if (-not $title -and $payload.session_id -and ($payload.transcript_path -replace '^\\\\\?\\') -match '^(.*?)[\\/]sessions[\\/]') {
        try {
            $hit = [System.IO.File]::ReadAllLines("$($Matches[1])/session_index.jsonl", $utf8) |
                Where-Object { $_.Contains([string]$payload.session_id) } | Select-Object -Last 1
            if ($hit) { $title = [string]($hit | ConvertFrom-Json).thread_name }
        } catch {}
    }
    $clean = { param($s) (("$s" -replace '[*`#>|]+', '') -replace '\s+', ' ').Trim() }
    $cut = { param($s, $n) if ($s.Length -gt $n) { $s.Substring(0, $n) + '…' } else { $s } }
    $title = & $clean $title
    $step = & $clean ($last -split "`n" | Where-Object { $_ -match '\w' } | Select-Object -First 1)

    # claude-opus-5-6 -> Opus 5.6, claude-haiku-4-5-20251001 -> Haiku 4.5
    $name = $model -replace '\[.*\]$', '' -replace '^.*claude-', '' -replace '-v\d+(:\d+)?$', '' `
        -replace '-\d{8}$', '' -replace '(?<=\d)-(?=\d)', '.'
    $name = @($name -split '[-_\s]+' | Where-Object { $_ } | ForEach-Object {
        if ($_ -eq 'gpt') { 'GPT' } else { $_.Substring(0, 1).ToUpper() + $_.Substring(1) }
    }) -join ' '
    $who = if (-not $name) { '未知模型' } elseif ($effort) { "$name $effort" } else { $name }

    $what = if ($title) { "$project「$title」" } else { "$project " }
    $subject = if ($step) { "$who 提交：${what}做到「$(& $cut $step 40)」时触发 auto-git 自动提交" }
               else { "$who 提交：${what}进行中触发 auto-git 自动提交" }
    $msg = @($subject, '', "模型：$(if ($model) { $model } else { '未知' })")
    if ($effort) { $msg += "effort：$effort" }
    $msg += "项目：$project", "分支：$branch"
    if ($title) { $msg += "任务：$title" }
    if ($step) { $msg += "这一步：$(& $cut $step 200)" }
    if ($payload.session_id) { $msg += "会话：$($payload.session_id)" }
    # Through a file: Chinese passed on the command line gets garbled on Windows.
    [System.IO.File]::WriteAllText($msgFile, ($msg -join "`n") + "`n", $utf8)

    # --- Save ---------------------------------------------------------------

    $env:GIT_AUTHOR_NAME = $env:GIT_COMMITTER_NAME = "$who (auto-git)"
    $env:GIT_AUTHOR_EMAIL = $env:GIT_COMMITTER_EMAIL = 'auto-git@localhost'
    $parent = if ($head) { @('-p', $head) } else { @() }
    $commit = git commit-tree $tree @parent -F $msgFile 2>$null
    if ($commit) { git update-ref --create-reflog -m 'auto-git' $ref $commit *> $null }
} catch {
} finally {
    Remove-Item -LiteralPath $tmpIndex, "$tmpIndex.lock", $msgFile -Force -ErrorAction SilentlyContinue
}

exit 0
