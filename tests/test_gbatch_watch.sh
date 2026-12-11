#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
watcher=$root/bin/git/gbatch-watch
tmp=$(mktemp -d)
pid=
cleanup() {
  if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT
export HOME="$tmp/home" GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@example.invalid \
  GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@example.invalid
fail() { echo "FAIL: $1" >&2; cat "$tmp/out" >&2; exit 1; }
wait_for() {
  local i
  for ((i=0; i<150; i++)); do "$@" && return 0; sleep .1; done
  fail "timed out: $*"
}
contains() { grep -qF "$1" "$tmp/out"; }
start() { "$watcher" "$@" > "$tmp/out" 2>&1 & pid=$!; }
stop() { kill "$pid"; wait "$pid" || :; pid=; }

git init -q -b main "$tmp/repo"
cd "$tmp/repo"
echo base > file
git add file
git commit -qm base
git branch feat/a
git branch feat/b
git worktree add -qb batch/test "$tmp/batch" main
cd "$tmp/batch"
# Baseline, unchanged waiting, and concurrent watcher exclusion.
start main feat/a feat/b
sleep .3
kill -0 "$pid" || fail 'watcher did not stay running'
head_before=$(git rev-parse HEAD)
if "$watcher" main > "$tmp/second" 2>&1; then fail 'second watcher accepted'; fi
grep -q 'Another gbatch-watch' "$tmp/second" || fail 'lock message'
sleep 10.2
[[ $(git rev-parse HEAD) == "$head_before" ]] || fail 'unchanged branches created commit'
# Advance two branches; the next pass merges them in argument order.
cd "$tmp/repo"
git switch -q feat/a
echo a > a
git add a
git commit -qm a
git switch -q feat/b
echo b > b
git add b
git commit -qm b
cd "$tmp/batch"
wait_for contains 'Merging feat/b'
wait_for git merge-base --is-ancestor refs/heads/feat/b HEAD
git merge-base --is-ancestor refs/heads/feat/a HEAD || fail 'feat/a not merged'
[[ $(git rev-list --count --merges "$head_before"..HEAD) == 2 ]] || fail 'merge count'
first_merge=$(git rev-list --reverse --merges "$head_before"..HEAD | head -n 1)
[[ $(git rev-parse "$first_merge^2") == $(git rev-parse refs/heads/feat/a) ]] || fail 'merge order'
stop
# Dirty and pre-existing merges must not be touched.
echo dirty > untracked
if "$watcher" main > "$tmp/out" 2>&1; then fail 'dirty worktree accepted'; fi
[[ -f untracked ]] || fail 'dirty file lost'
rm untracked
cd "$tmp/repo"
git switch -q main
echo main > file
git commit -qam main
git switch -q feat/a
echo feature > file
git commit -qam feature
cd "$tmp/batch"
# Main merges first, then feat/a conflicts and preserves its merge state.
if "$watcher" main feat/a > "$tmp/out" 2>&1; then fail 'conflict accepted'; fi
contains 'Merge of feat/a failed' || fail 'conflicting branch not named'
[[ -n $(git ls-files --unmerged) ]] || fail 'conflict not preserved'
if "$watcher" main > "$tmp/out" 2>&1; then fail 'existing merge accepted'; fi
contains 'existing merge' || fail 'existing merge message'
echo resolved > file
git add file
git commit -qm resolved
start main feat/a
sleep .3
kill -0 "$pid" || fail 'restart failed'
[[ $(cat file) == resolved ]] || fail 'resolution lost'
stop
if "$watcher" missing > "$tmp/out" 2>&1; then fail 'missing branch accepted'; fi
cd "$tmp/repo"
if "$watcher" main > "$tmp/out" 2>&1; then fail 'non-batch branch accepted'; fi
echo 'PASS: gbatch-watch'
