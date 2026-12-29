#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
merge=$root/bin/git/gbatch-merge
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp/home" GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@example.invalid \
  GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@example.invalid
fail() { echo "FAIL: $1" >&2; cat "$tmp/out" >&2; exit 1; }
git init -q -b main "$tmp/repo"
cd "$tmp/repo"
printf 'base\n' > file
git add file
git commit -qm base
git branch feat/a
git branch feat/b
git worktree add -qb batch/test "$tmp/batch" main
printf 'main\n' > main-file
git add main-file
git commit -qm main
git switch -q feat/a
printf 'a\n' > a
git add a
git commit -qm a
git switch -q feat/b
printf 'b\n' > b
git add b
git commit -qm b
printf ' feat/a\t\n \t:paused\n \t\nmissing\n\tfeat/b ' > "$tmp/batch/.seen-branches.txt"
printf 'wrong-list\n' > "$tmp/batch/.gbatch-branches.txt"
mkdir "$tmp/batch/subdir"
cd "$tmp/batch/subdir"
"$merge" > "$tmp/out" 2> "$tmp/err" || fail 'linked worktree merge failed'
grep -q 'missing' "$tmp/err" || fail 'missing branch warning not on stderr'
[[ $(grep -c '^Warning: branch not found' "$tmp/err") == 1 ]] || fail 'unexpected warning for a blank or commented entry'
for branch in main feat/a feat/b; do
  git merge-base --is-ancestor "$branch" HEAD || fail "$branch not merged"
done
[[ $(git rev-parse HEAD^2) == $(git rev-parse feat/b) ]] || fail 'last merge order'
[[ $(git rev-parse HEAD^1^2) == $(git rev-parse feat/a) ]] || fail 'first feature merge order'
[[ $(git rev-parse HEAD^1^1) == $(git rev-parse main) ]] || fail 'main merge order'
[[ -f ../main-file && -f ../a && -f ../b ]] || fail 'merged files missing'
# Missing list must fail before merging main.
git worktree add -qb batch/missing "$tmp/missing" feat/a
before=$(git -C "$tmp/missing" rev-parse HEAD)
if (cd "$tmp/missing" && "$merge") > "$tmp/out" 2>&1; then fail 'missing list accepted'; fi
[[ $(git -C "$tmp/missing" rev-parse HEAD) == "$before" ]] || fail 'merged before checking list'
# The primary worktree is supported too.
cd "$tmp/repo"
printf 'feat/a\n' > .gbatch-branches.txt
"$merge" > "$tmp/out" 2>&1 || fail 'primary worktree merge failed'
git merge-base --is-ancestor main HEAD || fail 'primary worktree main not merged'
# A conflict stops before later branches and leaves the merge for resolution.
git switch -q main
printf 'main conflict\n' > file
git commit -qam 'main conflict'
git switch -q feat/a
printf 'feature conflict\n' > file
git commit -qam 'feature conflict'
git worktree add -qb batch/conflict "$tmp/conflict" feat/a
printf 'feat/b\n' > "$tmp/conflict/.gbatch-branches.txt"
if (cd "$tmp/conflict" && "$merge") > "$tmp/out" 2>&1; then fail 'conflict accepted'; fi
[[ -n $(git -C "$tmp/conflict" ls-files --unmerged) ]] || fail 'conflict not preserved'
[[ ! -e "$tmp/conflict/b" ]] || fail 'continued after conflict'
echo 'PASS: gbatch-merge'
