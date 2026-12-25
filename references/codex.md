# auto-git in Codex (ChatGPT desktop app or `codex` CLI)

Same procedure as SKILL.md, same scripts. Only these things differ.

| | Claude Code | Codex |
|---|---|---|
| Hook registration | `.claude/settings.json` | `.codex/hooks.json` |
| Scripts | `.claude/hooks/` | `.codex/hooks/` |
| Per-round note (step 6) | `CLAUDE.md` | `AGENTS.md` |
| Project path in the command | `$CLAUDE_PROJECT_DIR` | not available, ask git (see below) |

A project used by both gets both registrations and both copies of the script, so
each tool snapshots its own rounds. The two copies must be the same version.

## Register the hook

Merge into `.codex/hooks.json`, keeping whatever is there. Register both commands
so the project works on either system, and copy both `autocommit.sh` and
`autocommit.ps1` to `.codex/hooks/`:

```json
{
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash \"$(git rev-parse --show-toplevel)/.codex/hooks/autocommit.sh\"",
            "commandWindows": "pwsh -NoProfile -Command \"& ('./' + (git rev-parse --show-cdup) + '.codex/hooks/autocommit.ps1')\"",
            "timeout": 30
          }
        ]
      }
    ]
  }
}
```

The Windows command uses `--show-cdup` (a relative path) on purpose: PowerShell
garbles a non-ASCII absolute path coming back from git, and the hook then fails
without a word.

`progress-check`, if the user opted in, goes before it in the same way.

Codex's sandbox keeps `.git` and `.codex` read-only, so `git init`, commits, and
writing the hook file go through its approval prompt. If approval is refused, say
which step is left instead of working around it.

## The user has to trust it

Codex skips a new or changed hook until the user has reviewed it, without an error
in the chat. After installing, tell the user to trust the project and then the hook
(`/hooks` in the CLI, or Settings > Hooks in the app). Updating the registered
command means trusting it again. Don't edit the trust records yourself.

Then check it: make a small change, let the round end, and look for the snapshot
with `git log -g --format='%gd %an | %s' refs/auto-git/<branch>`.

## What the message contains

Codex sends the model but not the effort or the chat title. The script reads the
effort from the session transcript (`turn_context`, or `configuration_update` when
the chat has no effort of its own) and the title from `session_index.jsonl`, both
in the Codex home folder. A chat with no title is shown with the project name only.
