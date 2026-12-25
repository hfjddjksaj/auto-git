# auto-git

A [Claude Code](https://claude.com/claude-code) skill that gives any code
project an automatic, per-round git safety net — your work is saved
every round and is never lost, with readable progress tracking on top.

## What it does

When activated in a code project, Claude:

1. Runs `git init`, writes a sensible `.gitignore` (with a mandatory secrets
   block), creates `status.md` + `progress.md`, and makes the initial commit.
2. With your explicit approval, installs a project-local **Stop hook** that
   runs after every round:
   - **autocommit** — saves anything left uncommitted as a snapshot commit on
     `refs/auto-git/<branch>`, outside your branch, with a message that says which
     model and effort, project, and step it came from. It never touches the branch or the
     index, never pushes, and always exits 0.
3. Offers one more hook as a **separate, opt-in choice, not installed by
   default**, with its consequences spelled out first:
   - **progress-check** — if a round changed files but left both `status.md`
     and `progress.md` untouched, it blocks the stop once with a reminder so
     Claude (which has the context) refreshes them and commits. Trade-off: some
     rounds take one extra beat, and it can also fire on your own manual edits.
     It never loops and never writes content itself.
4. Records a per-round routine in the project's `CLAUDE.md` so future sessions
   keep the progress files current and write meaningful commit messages.

## The two progress files

They have deliberately opposite semantics, so neither turns into the other:

| file | what it is | write semantics |
| --- | --- | --- |
| `status.md` | a snapshot of the project **now** — current status, active decisions, next steps, known issues | overwrite: anything completed, superseded, or fixed gets **deleted** |
| `progress.md` | the project's **history** — dated entries, newest at the top | append-only: never rewrite or delete past entries |

`progress.md` gets an entry only for a *meaningful node* — a feature landing, a
decision, a real bug fixed, a direction change. Typo fixes and formatting passes
stay in `git log` where they belong. That filter is what keeps the history worth
reading, and it's what makes deleting freely from `status.md` safe.

Projects set up under the older single-file layout (`progress.md` as the
snapshot) get split automatically the next time the skill runs there.

Cross-platform: every hook ships as both bash (`.sh`, macOS/Linux) and
PowerShell (`.ps1`, Windows).

## Install

Clone into your personal Claude Code skills directory:

**macOS / Linux**

```bash
git clone https://github.com/hfjddjksaj/auto-git.git ~/.claude/skills/auto-git
```

**Windows (PowerShell)**

```powershell
git clone https://github.com/hfjddjksaj/auto-git.git "$env:USERPROFILE\.claude\skills\auto-git"
```

Then start a **new** Claude Code session in any code project and say something
like *"set up auto-git"* / *"开启自动提交"* — or just start building; the skill
triggers automatically when a new code project is scaffolded. The hooks are
only ever installed per-project, and only after you approve them.

**Update later:**

```bash
git -C ~/.claude/skills/auto-git pull
```

## Layout

```
SKILL.md                      # the skill definition Claude Code loads
scripts/
  autocommit.sh / .ps1        # Stop hook: snapshot outside the branch (never pushes)
  progress-check.sh / .ps1    # Stop hook: stale progress-file reminder (opt-in)
assets/
  gitignore-base.txt          # universal .gitignore starting point
  status-template.md          # status.md template (snapshot)
  progress-template.md        # progress.md template (history)
references/
  gitignore-languages.md      # per-language .gitignore blocks
```

## Safety rules

- Local-first: only ever **adds** commits — no reset, rebase, amend, or
  force-push.
- The hook writes only to `refs/auto-git/`: it can't put half-finished work on
  your branch, and nothing here pushes. You push when you want to.
- Secrets block in `.gitignore` is mandatory, as is `.claude/worktrees/` so a
  worktree never gets committed into its parent. Hooks respect `.gitignore`.
- Hooks always exit 0 — they can never block or break your session.
- Hooks are worktree-aware: they act on the tree Claude is actually working in,
  so work on a worktree branch is saved under *that* branch's name.

## Codex / ChatGPT

The same skill works there: link or copy this folder to `~/.codex/skills/auto-git`.
Hooks go in `.codex/hooks.json`, and Codex only runs them after you trust the
project and the hook. Details in `references/codex.md`.

## Getting work back

```bash
git log -g --format='%gd %cd %s' refs/auto-git/main        # list snapshots
git restore --source='refs/auto-git/main@{0}' -- <path>    # bring a file back
```

git's own gc removes older snapshots after about 30 days.

## License

[MIT](LICENSE)

---

## 中文说明

这是一个 Claude Code skill：为代码项目提供每轮自动存快照的安全网 ——
每一轮没提交的改动都会存下来，不会丢失，并自动维护两个进度文件：
`status.md` 记录项目**当前**状态（覆盖式，做完的、被推翻的、修好的直接删掉），
`progress.md` 记录项目**历史**（只追加，最新的在最上面，只写有意义的节点）。

**安装**（macOS / Linux）：

```bash
git clone https://github.com/hfjddjksaj/auto-git.git ~/.claude/skills/auto-git
```

Windows（PowerShell）：

```powershell
git clone https://github.com/hfjddjksaj/auto-git.git "$env:USERPROFILE\.claude\skills\auto-git"
```

装好后，在任意代码项目里**新开**一个 Claude Code 会话，说"开启自动提交"即可；
新建项目时 skill 也会自动触发。autocommit hook 只会装进具体项目，且安装前会
征求你的同意；它把没提交的改动存成快照，放在 `refs/auto-git/<分支>`，**不进分支，
也不推送**，提交信息写明是哪个模型、什么 effort、在做哪个项目的哪一步。另一个 hook
progress-check（进度提醒）是**可选项**，安装时单独询问，不同意就不装。

在 ChatGPT（Codex）里也能用：把这个目录链接或复制到 `~/.codex/skills/auto-git`，见 `references/codex.md`。

看快照：`git log -g --format='%gd %cd %s' refs/auto-git/main`
取回文件：`git restore --source='refs/auto-git/main@{0}' -- <路径>`

旧版本里 `progress.md` 本身就是快照；已经用旧版装好的项目，skill 下次在那里
跑到时会自动拆成 `status.md` + `progress.md`，不会丢内容。

更新：`git -C ~/.claude/skills/auto-git pull`
