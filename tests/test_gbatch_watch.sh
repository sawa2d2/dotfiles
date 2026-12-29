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
mkdir "$tmp/bin"
cat > "$tmp/bin/sleep" <<'SH'
#!/bin/sh
echo 'watcher entered polling sleep'
exec /bin/sleep "$@"
SH
chmod +x "$tmp/bin/sleep"
start() { PATH="$tmp/bin:$PATH" "$watcher" "$@" > "$tmp/out" 2>&1 & pid=$!; }
stop() { kill "$pid"; wait "$pid" || :; pid=; }

git init -q -b main "$tmp/repo"
cd "$tmp/repo"
git init -q --bare "$tmp/origin.git"
git remote add origin "$tmp/origin.git"
git config core.excludesFile "$root/home/.git.d/.gitignore_global"
cat > .git/hooks/pre-push <<'HOOK'
#!/bin/sh
echo push >> "$2.calls"
HOOK
chmod +x .git/hooks/pre-push
echo base > file
git add file
git commit -qm base
git branch feat/a
git branch feat/b
git worktree add -qb batch/test "$tmp/batch" main
cd "$tmp/batch"
if "$watcher" > "$tmp/out" 2>&1; then fail 'missing record accepted'; fi
contains '.seen-branches.txt' || fail 'missing record not named'
# Explicit branches work without a record and exclude concurrent watchers.
start main feat/a feat/b
sleep .3
kill -0 "$pid" || fail 'watcher did not stay running'
head_before=$(git rev-parse HEAD)
if "$watcher" main > "$tmp/second" 2>&1; then fail 'second watcher accepted'; fi
grep -q 'Another gbatch-watch' "$tmp/second" || fail 'lock message'
sleep 3.2
[[ $(git rev-parse HEAD) == "$head_before" ]] || fail 'unchanged branches created commit'
[[ ! -e "$tmp/origin.git.calls" ]] || fail 'unchanged pass pushed'
stop
# Watch the recorded branches from a subdirectory, with main first.
printf '\tfeat/b \n \t:paused\n \t\nmain\nfeat/b\n feat/a\t' > .seen-branches.txt
mkdir subdir
cd "$tmp/repo"
git commit -q --allow-empty -m advance-main
git switch -q feat/a
echo a > a
git add a
git commit -qm a
git switch -q feat/b
echo b > b
git add b
git commit -qm b
cd "$tmp/batch/subdir"
start
cd ..
wait_for contains 'Merging feat/b'
wait_for git merge-base --is-ancestor refs/heads/feat/a HEAD
[[ $(git rev-list --count --merges "$head_before"..HEAD) == 3 ]] || fail 'merge count'
for entry in 'HEAD~2 main' 'HEAD~1 feat/b' 'HEAD feat/a'; do
  read -r merge branch <<< "$entry"
  [[ $(git rev-parse "$merge^2") == $(git rev-parse "refs/heads/$branch") ]] || fail "merge order: $branch"
done
published=$(git rev-parse HEAD)
batch_published() { [[ $(git --git-dir="$tmp/origin.git" rev-parse -q --verify refs/heads/batch/test) == "$published" ]]; }
wait_for batch_published
stop
rm .seen-branches.txt
[[ $(git --git-dir="$tmp/origin.git" for-each-ref --format='%(refname)') == refs/heads/batch/test ]] || fail 'unexpected remote refs'
[[ $(cat "$tmp/origin.git.calls") == push ]] || fail 'expected one push for all merges'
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
batch_published || fail 'partial pass moved remote batch branch'
[[ $(cat "$tmp/origin.git.calls") == push ]] || fail 'partial pass pushed'
published=$(git rev-parse HEAD)
start main feat/a
wait_for contains 'watcher entered polling sleep'
batch_published || fail 'restart did not publish resolved HEAD before polling'
[[ $(cat file) == resolved ]] || fail 'resolution lost'
stop
[[ $(wc -l < "$tmp/origin.git.calls") -eq 2 ]] || fail 'expected one restart push'
start main feat/a
wait_for contains 'watcher entered polling sleep'
stop
[[ $(wc -l < "$tmp/origin.git.calls") -eq 2 ]] || fail 'equal startup pushed'
# Advance the remote independently, leaving the tracking ref stale.
remote_tip=$(git commit-tree 'HEAD^{tree}' -p "$published" -m remote)
git push -q origin "$remote_tip:refs/heads/batch/test"
git update-ref refs/remotes/origin/batch/test "$published"
git commit -q --allow-empty -m diverge
start main feat/a
wait_for contains 'watcher entered polling sleep'
stop
[[ $(wc -l < "$tmp/origin.git.calls") -eq 3 ]] || fail 'diverged startup pushed'
[[ $(git --git-dir="$tmp/origin.git" rev-parse refs/heads/batch/test) == "$remote_tip" ]] || fail 'diverged startup moved remote'
# A later merge still attempts publication and reports the rejection.
git -C "$tmp/repo" switch -q feat/b
git -C "$tmp/repo" commit -q --allow-empty -m advance
start feat/b
watcher_exited() { ! kill -0 "$pid" 2>/dev/null; }
wait_for watcher_exited
if wait "$pid"; then fail 'rejected push returned success'; fi
pid=
contains '[rejected]' || fail 'expected push rejection'
[[ $(git --git-dir="$tmp/origin.git" rev-parse refs/heads/batch/test) == "$remote_tip" ]] || fail 'rejected push changed remote'
if "$watcher" missing > "$tmp/out" 2>&1; then fail 'missing branch accepted'; fi
cd "$tmp/repo"
if "$watcher" main > "$tmp/out" 2>&1; then fail 'non-batch branch accepted'; fi
# Dev reads the main worktree's live record and publishes completed passes.
git switch -q main
git worktree add -qb dev "$tmp/dev tree" main
git push -q origin refs/heads/dev
pushes_before_dev=$(wc -l < "$tmp/origin.git.calls")
dev_git() { git -C "$tmp/dev tree" "$@"; }
remote_dev() { git --git-dir="$tmp/origin.git" rev-parse refs/heads/dev; }
check_dev_pushes() {
  [[ $(wc -l < "$tmp/origin.git.calls") -eq $((pushes_before_dev + $1)) ]] || fail "expected $1 dev push attempts"
}
dev_published() { [[ $(remote_dev) == $(dev_git rev-parse HEAD) ]]; }
git worktree add -qb feat/live "$tmp/a" main
git worktree add -q "$tmp/b" feat/b
git -C "$tmp/a" commit -q --allow-empty -m added
git commit -q --allow-empty -m dev-main
main_head=$(git rev-parse HEAD)
echo staged >> file
git add file
echo unstaged >> file
echo untouched > scratch
printf 'feat/later\nfeat/b\nmain\nfeat/b' > .gbatch-branches.txt
mkdir sub
cd sub
start --target dev
wait_for contains 'watcher entered polling sleep'
contains 'Warning: No such local branch: feat/later' || fail 'missing dev source not named in warning'
check_dev_pushes 1
dev_published || fail 'multi-merge pass did not publish dev'
[[ $(dev_git rev-parse HEAD^2) == $(git rev-parse feat/b) &&
   $(dev_git rev-parse HEAD~1^2) == "$main_head" ]] || fail 'dev merge order'
git worktree add -qb feat/later "$tmp/later" "$main_head"
git -C "$tmp/later" commit -q --allow-empty -m later
wait_for dev_git merge-base --is-ancestor feat/later HEAD
wait_for dev_published
stop
check_dev_pushes 2
# Restart with unchanged tips and a remote dev behind local dev.
dev_git commit -q --allow-empty -m local-only
last_published=$(remote_dev)
start --target dev
two_polls() { [[ $(grep -c 'watcher entered polling sleep' "$tmp/out") -ge 2 ]]; }
wait_for two_polls
check_dev_pushes 2
[[ $(remote_dev) == "$last_published" ]] || fail 'unchanged pass moved remote dev'
printf 'feat/live\n' > ../.gbatch-branches.txt
git -C "$tmp/b" commit -q --allow-empty -m removed
wait_for dev_git merge-base --is-ancestor feat/live HEAD
if dev_git merge-base --is-ancestor feat/b HEAD; then fail 'removed branch updated'; fi
wait_for dev_published
check_dev_pushes 3
stop
last_published=$(remote_dev)
echo dev > "$tmp/dev tree/file"
dev_git commit -qam dev-side
printf 'feat/b\nfeat/live\n' > ../.gbatch-branches.txt
echo conflict > "$tmp/a/file"
git -C "$tmp/a" commit -qam source-side
start --target dev
wait_for watcher_exited
if wait "$pid"; then fail 'dev conflict accepted'; fi
pid=
contains 'Merge of feat/live failed' || fail 'dev conflict not reported'
[[ $(dev_git rev-parse MERGE_HEAD) == $(git rev-parse feat/live) &&
   -n $(dev_git ls-files --unmerged) ]] || fail 'dev conflict not preserved'
dev_git merge-base --is-ancestor feat/b HEAD || fail 'missing clean merge before conflict'
check_dev_pushes 3
[[ $(remote_dev) == "$last_published" ]] || fail 'conflict moved remote dev'
dev_git merge --abort
# Create an independent remote commit and advance dev in a clean pass.
remote_dev_tip=$(git --git-dir="$tmp/origin.git" commit-tree "$last_published^{tree}" -p "$last_published" -m remote-dev)
git --git-dir="$tmp/origin.git" update-ref refs/heads/dev "$remote_dev_tip" "$last_published"
printf 'feat/b\n' > ../.gbatch-branches.txt
git -C "$tmp/b" commit -q --allow-empty -m advance-after-conflict
start --target dev
wait_for watcher_exited
if wait "$pid"; then fail 'rejected dev push returned success'; fi
pid=
contains '[rejected]' || fail 'expected dev push rejection'
dev_git merge-base --is-ancestor feat/b HEAD || fail 'missing local merge after rejection'
check_dev_pushes 4
[[ $(remote_dev) == "$remote_dev_tip" ]] || fail 'rejection changed remote history'
[[ $(git --git-dir="$tmp/origin.git" for-each-ref --format='%(refname)') == $'refs/heads/batch/test\nrefs/heads/dev' ]] || fail 'unexpected remote refs after dev passes'
[[ $(git --git-dir="$tmp/origin.git" rev-parse refs/heads/batch/test) == "$remote_tip" ]] || fail 'dev pass moved remote batch branch'
cd ..
[[ $(git symbolic-ref --short HEAD) == main && $(git rev-parse HEAD) == "$main_head" &&
   $(git show :file) == $'main\nstaged' && $(cat file) == $'main\nstaged\nunstaged' &&
   $(cat scratch) == untouched ]] || fail 'main edits changed'
echo 'PASS: gbatch-watch'
