#!/usr/bin/env bash
# auto-git-version: 3
# auto-git Stop hook (macOS / Linux — and Windows, where Claude Code runs hook
# commands through Git Bash).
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
# Worktree-aware: it snapshots the tree Claude is *actually working in*. Inside
# a git worktree the session's cwd is the worktree while CLAUDE_PROJECT_DIR still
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

# --- Snapshot ---------------------------------------------------------------

[ -n "$(git status --porcelain 2>/dev/null)" ] || exit 0

git_dir="$(git rev-parse --absolute-git-dir 2>/dev/null)" || exit 0
top="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
tmp_index="$git_dir/auto-git-index.$$"
msg_file="$git_dir/auto-git-msg.$$"
trap 'rm -f "$tmp_index" "$tmp_index.lock" "$msg_file"' EXIT

# Stage into a throwaway copy of the index, so whatever is really staged (and an
# unresolved merge) stays exactly as it is. .gitignore is respected as usual.
real_index="$(git rev-parse --git-path index 2>/dev/null)"
[ -f "$real_index" ] && cp "$real_index" "$tmp_index" 2>/dev/null
GIT_INDEX_FILE="$tmp_index" git add -A --ignore-errors >/dev/null 2>&1
tree="$(GIT_INDEX_FILE="$tmp_index" git write-tree 2>/dev/null)" || exit 0

head="$(git rev-parse -q --verify HEAD 2>/dev/null || true)"
branch="$(git symbolic-ref -q --short HEAD 2>/dev/null || true)"
[ -n "$branch" ] || branch="detached-$(basename "$top")"
ref="refs/auto-git/$branch"

# Nothing new: same content as HEAD, or as the last snapshot on this HEAD.
[ -n "$head" ] && [ "$tree" = "$(git rev-parse -q --verify "$head^{tree}" 2>/dev/null)" ] && exit 0
if [ "$tree" = "$(git rev-parse -q --verify "$ref^{tree}" 2>/dev/null)" ] &&
   [ "$head" = "$(git rev-parse -q --verify "$ref^1" 2>/dev/null)" ]; then
  exit 0
fi

# --- Message ----------------------------------------------------------------
# Which model at which effort, which project, which step. Model and effort come
# from the hook payload (the transcript is the fallback); the step comes from the
# session's title and the first line of the last reply. Codex sends the model but
# not the effort or a title: those are in its transcript and session index. Perl ships with Git Bash and
# macOS; without it the short fallback message below is used.

common_dir="$(cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd)"
case "$common_dir" in
  */.git) project="$(basename "${common_dir%/.git}")" ;;  # a worktree reports its main repo
  *)      project="$(basename "$top")" ;;
esac

printf '%s' "$INPUT" | AG_PROJECT="$project" AG_BRANCH="$branch" perl -Mutf8 -MJSON::PP -MEncode -e '
  use strict; use warnings;
  binmode STDOUT, ":utf8";
  my $json = JSON::PP->new->utf8->allow_nonref;
  local $/;
  my $in = eval { $json->decode(scalar <STDIN>) } || {};
  my ($title, $last) = ("", $in->{last_assistant_message} // "");
  my $model = $in->{model} // ""; $model = $model->{id} // "" if ref $model eq "HASH";
  my $effort = $in->{effort} // ""; $effort = $effort->{level} // "" if ref $effort eq "HASH";
  if (my $path = $in->{transcript_path}) {
    if (open my $fh, "<:raw", $path) {          # only the tail: these files get large
      my $size = -s $fh; my $max = 4_000_000;
      seek $fh, $size - $max, 0 if $size > $max;
      my @lines = split /\n/, <$fh>;
      for my $l (reverse @lines) {
        last if $title ne "" && $last ne "" && $model ne "";
        if ($title eq "" && $l =~ /"type":"(?:ai|custom)-title"/) {
          my $d = eval { $json->decode($l) } or next;
          $title = $d->{customTitle} // $d->{aiTitle} // "";
        } elsif ($effort eq "" && $l =~ /"type":"(?:turn_context|configuration_update)"/) {   # Codex
          my $d = eval { $json->decode($l) } or next;
          $effort = $d->{payload}{effort} // $d->{payload}{reasoning}{effort} // "";
        } elsif (($last eq "" || $model eq "") && $l =~ /"type":"assistant"/) {
          my $d = eval { $json->decode($l) } or next;
          next if $d->{isSidechain};
          if ($model eq "" && ($d->{message}{model} // "") !~ /^(?:<|$)/) {
            $model = $d->{message}{model}; $effort = $d->{effort} // "" if $effort eq "";
          }
          next if $last ne "";
          for my $c (@{ ref $d->{message}{content} eq "ARRAY" ? $d->{message}{content} : [] }) {
            $last = $c->{text} if ($c->{type} // "") eq "text" && ($c->{text} // "") =~ /\S/;
          }
        }
      }
    }
  }
  # Codex keeps titles in <codex home>/session_index.jsonl; the newest line wins.
  if ($title eq "" && $in->{session_id} && ($in->{transcript_path} // "") =~ m{^(.*?)[\\/]sessions[\\/]}) {
    if (open my $fh, "<:raw", "$1/session_index.jsonl") {
      for my $l (reverse split /\n/, <$fh>) {
        next if index($l, $in->{session_id}) < 0;
        my $d = eval { $json->decode($l) } or next;
        $title = $d->{thread_name} // ""; last;
      }
    }
  }
  my ($step) = grep { /\w/ } split /\n/, $last;
  $step //= "";
  $step =~ s/[*`#>|]+//g; s/\s+/ /g, s/^ | $//g for $step, $title;
  my $cut = sub { my ($s, $n) = @_; length($s) > $n ? substr($s, 0, $n) . "…" : $s };
  # claude-opus-5-6 -> Opus 5.6, claude-haiku-4-5-20251001 -> Haiku 4.5
  (my $name = $model) =~ s/\[.*\]$//;
  $name =~ s/^.*claude-//; $name =~ s/-v\d+(?::\d+)?$//; $name =~ s/-\d{8}$//; $name =~ s/(?<=\d)-(?=\d)/./g;
  $name = join " ", map { /^gpt$/i ? "GPT" : ucfirst } split /[-_\s]+/, $name;
  my $who = $name ne "" ? $name . ($effort ne "" ? " $effort" : "") : "未知模型";
  my $project = decode("UTF-8", $ENV{AG_PROJECT}); my $branch = decode("UTF-8", $ENV{AG_BRANCH});
  my $what = $project . ($title ne "" ? "「" . $title . "」" : " ");
  my $subject = $step ne "" ? "$who 提交：${what}做到「" . $cut->($step, 40) . "」时触发 auto-git 自动提交"
                            : "$who 提交：${what}进行中触发 auto-git 自动提交";
  print "$subject\n\n模型：", $model || "未知", "\n";
  print "effort：$effort\n" if $effort ne "";
  print "项目：$project\n分支：$branch\n";
  print "任务：$title\n" if $title ne "";
  print "这一步：", $cut->($step, 200), "\n" if $step ne "";
  print "会话：$in->{session_id}\n" if $in->{session_id};
' >"$msg_file" 2>/dev/null
if [ ! -s "$msg_file" ]; then
  model="$(printf '%s' "$INPUT" | sed -n 's/.*"model" *: *"\([^"]*\)".*/\1/p')"
  effort="$(printf '%s' "$INPUT" | sed -n 's/.*"level" *: *"\([^"]*\)".*/\1/p')"
  printf '%s 提交：%s 进行中触发 auto-git 自动提交\n' "${model:-未知模型}${effort:+ $effort}" "$project" >"$msg_file"
fi

# --- Save -------------------------------------------------------------------

read -r subject <"$msg_file"
export GIT_AUTHOR_NAME="${subject%% 提交：*} (auto-git)" GIT_AUTHOR_EMAIL="auto-git@localhost"
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
commit="$(git commit-tree "$tree" ${head:+-p "$head"} -F "$msg_file" 2>/dev/null)" || exit 0
git update-ref --create-reflog -m "auto-git" "$ref" "$commit" >/dev/null 2>&1

exit 0
