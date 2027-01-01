#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
pid=
cleanup() {
  rm -f "$tmp/hold" "$tmp/pause"
  if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || :; wait "$pid" || :; fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT
export HOME="$tmp/home" GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@example.invalid \
  GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@example.invalid PATH="$root/bin/git:$PATH"
fail() { echo "FAIL: $*" >&2; cat "$tmp/log" >&2; exit 1; }
rebuild() { git seen rebuild >"$tmp/log" 2>&1; }
tip() { git rev-parse refs/heads/seen; }
remote_tip() { git --git-dir="$tmp/origin" rev-parse --verify --quiet refs/heads/seen; }
wait_published() {
  local i
  for ((i=0; i<100; i++)); do
    if [[ $(remote_tip) == "$(tip)" && $(git rev-parse 'seen^{tree}') == "$1" ]]; then return; fi
    sleep .1
  done
  fail 'watch did not publish expected tree'
}

git init -qb main "$tmp/main"
cd "$tmp/main"
git config core.excludesFile "$root/home/.git.d/.gitignore_global"
git init -q --bare "$tmp/origin"
git remote add origin "$tmp/origin"
echo base > file
git add file
git commit -qm base
for branch in a b; do
  git worktree add -qb "$branch" "$tmp/$branch" main
  echo "$branch" > "$tmp/$branch/$branch"
  git -C "$tmp/$branch" add "$branch"
  git -C "$tmp/$branch" commit -qm "$branch"
done
git branch '#first' b
git branch 'feat#second' a
record=$tmp/main/.seen-branches.txt
printf ' \t#first \t\n\t :a\n \t\n\n feat#second\t' > "$record"
primary_list=$(pwd -P)/.seen-branches.txt
[[ $(EDITOR=echo git seen edit) == "$primary_list" ]] || fail 'edit from primary worktree'
echo dirty >> file
git add file
echo unstaged >> file
cd "$tmp/a"
echo wrong > .seen-branches.txt
mkdir sub
cd sub
[[ $(EDITOR=echo git seen edit) == "$primary_list" ]] || fail 'edit from linked subdirectory'
mv "$record" "$record.saved"
if rebuild; then fail 'accepted missing primary list'; fi
if git show-ref --verify --quiet refs/heads/seen; then fail 'created seen before checking list'; fi
mv "$record.saved" "$record"
rebuild || fail 'linked rebuild'
[[ $(cat "$record") == $' \t#first \t\n\t :a\n \t\n\n feat#second\t' ]] || fail 'rebuild changed list'
[[ $(git rev-parse seen^2) == "$(git rev-parse a)" &&
   $(git rev-parse seen~1^2) == "$(git rev-parse b)" ]] || fail 'list order'
[[ $(git ls-tree --full-tree --name-only seen) == $'a\nb\nfile' ]] || fail 'initial tree'
before=$(tip)
rebuild || fail 'unchanged rebuild'
[[ $(tip) == "$before" ]] || fail 'unchanged tree advanced'
git worktree add -q "$tmp/target" seen
printf 'a\n:b\n' > "$record"
rebuild || fail 'target removal'
git merge-base --is-ancestor "$before" seen || fail 'rewrote seen history'
[[ $(git rev-parse 'seen^{tree}') == "$(git rev-parse 'a^{tree}')" &&
   -f $tmp/target/a && ! -e $tmp/target/b ]] || fail 'removed contents survived'
before=$(tip)
: > "$record"
echo dirty >> "$tmp/target/a"
if rebuild; then fail 'dirty target accepted'; fi
[[ $(tip) == "$before" && $(tail -1 "$tmp/target/a") == dirty ]] || fail 'dirty target changed'
git -C "$tmp/target" restore a
echo b > "$record"
echo b >> "$tmp/main/.git/info/exclude"
echo precious > "$tmp/target/b"
if rebuild; then fail 'ignored file overwritten'; fi
[[ $(cat "$tmp/target/b") == precious && $(tip) == "$before" ]] || fail 'lost ignored file'
rm "$tmp/target/b"
for branch in a b; do
  echo "$branch" > "$tmp/$branch/file"
  git -C "$tmp/$branch" commit -qam conflict
done
printf 'b\na\n' > "$record"
if rebuild; then fail 'conflict accepted'; fi
grep -q 'Cannot merge a' "$tmp/log" || fail 'conflicting branch not named'
grep -q "Seen source: a $(git rev-parse a)" "$tmp/log" || fail 'missing exact conflict source'
grep -q "Seen conflict: .* a $(git rev-parse a)" "$tmp/main/.git/git-seen-conflict" || fail 'missing repository conflict observation'
[[ $(tip) == "$before" && -z $(git -C "$tmp/target" status --porcelain) ]] || fail 'partial conflict update'
git tag tag-only main
echo tag-only > "$record"
if rebuild; then fail 'non-local branch accepted'; fi
[[ $(tip) == "$before" && $(cat "$record") == tag-only ]] || fail 'missing source changed seen or list'
for invalid in 'bad..name' 'bad name' $'bad\tname'; do
  echo "$invalid" > "$record"
  if git seen watch > "$tmp/log" 2>&1; then fail 'watch accepted invalid branch'; fi
  [[ $(cat "$record") == "$invalid" ]] || fail 'watch removed invalid input'
done

git branch '#keep.one' b
git branch '#keepXone' main
git branch keep-two main
printf ' keep-two\t\n  :a\n\t#keep.one \n \t\n#keepXone\n #keep.one\t' > "$record"
# Hold the first push and the wait after one unchanged poll.
wait_for_marker() {
  local i
  for ((i=0; i<100; i++)); do
    [[ -f $tmp/$1 ]] && return
    sleep .1
  done
  fail "watch did not reach $1"
}
REAL_SLEEP=$(command -v sleep)
export SEEN_TEST_DIR=$tmp REAL_SLEEP
mkdir "$tmp/bin"
cat > "$tmp/bin/sleep" <<'EOF'
#!/bin/sh
if [ "$1" = 3 ]; then
  if [ -f "$SEEN_TEST_DIR/rebuilding" ]; then
    echo retry >> "$SEEN_TEST_DIR/retries"
  elif [ -f "$SEEN_TEST_DIR/polled" ]; then
    touch "$SEEN_TEST_DIR/idle"
    while [ -e "$SEEN_TEST_DIR/pause" ]; do "$REAL_SLEEP" .05; done
  fi
  touch "$SEEN_TEST_DIR/polled"
  exec "$REAL_SLEEP" .3
fi
exec "$REAL_SLEEP" "$@"
EOF
cat > "$tmp/main/.git/hooks/pre-push" <<'EOF'
#!/bin/sh
touch "$SEEN_TEST_DIR/pushing"
while [ -e "$SEEN_TEST_DIR/hold" ]; do "$REAL_SLEEP" .05; done
EOF
cat > "$tmp/bin/agent-task" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ $# -ge 6 && $1 == seen-verify ]]
git merge-base --is-ancestor "$3" "$6"
git merge-base --is-ancestor "$5" "$6"
printf '%s\n' "$@" > "$SEEN_TEST_DIR/check-input.tmp"
mv "$SEEN_TEST_DIR/check-input.tmp" "$SEEN_TEST_DIR/check-input"
EOF
chmod +x "$tmp/bin/sleep" "$tmp/bin/agent-task" "$tmp/main/.git/hooks/pre-push"
export AGENT_CONFIG_SEEN_ORIGIN="$tmp/fake-origin.json"
touch "$tmp/hold" "$tmp/pause"
PATH="$tmp/bin:$PATH" git seen watch > "$tmp/log" 2>&1 & pid=$!
wait_for_marker pushing
if git -C "$tmp/target" seen rebuild >"$tmp/busy" 2>&1; then fail 'rebuild accepted during push'; fi
rm "$tmp/hold"
wait_published "$(git rev-parse 'b^{tree}')"
wait_for_marker check-input
grep -q '^seen-verify$' "$tmp/check-input" || fail 'no speculative check handoff'
grep -q "^$(git rev-parse b)$" "$tmp/check-input" || fail 'missing exact branch tip in speculative check'
[[ ! -f "$tmp/main/.git/git-seen-conflict" ]] || fail 'stale conflict after successful rebuild'
published=$(tip)

wait_for_marker idle
# Keep the manual rebuild inside git merge across two watch polls.
cat > "$tmp/main/.git/hooks/post-merge" <<'EOF'
#!/bin/sh
cd "$SEEN_TEST_DIR" || exit 1
[ -f pause ] || exit 0
touch rebuilding
rm pause
for i in $(seq 1 60); do
  [ -f retries ] && [ "$(wc -l < retries)" -ge 2 ] && break
  "$REAL_SLEEP" .05
done
rm rebuilding
EOF
chmod +x "$tmp/main/.git/hooks/post-merge"
git branch -f '#keep.one' main
git -C "$tmp/target" seen rebuild >"$tmp/rebuild" 2>&1 || { cat "$tmp/rebuild"; fail 'idle rebuild blocked'; }
[[ $(tip) != "$published" && $(remote_tip) == "$published" ]] || fail 'idle rebuild did not advance only local seen'
grep -q 'update in progress' "$tmp/busy" || fail 'unclear contention'
[[ $(grep -c 'seen is current' "$tmp/log") == 1 ]] || fail 'expected one idle message'
kill -0 "$pid" 2>/dev/null || fail 'watch exited during manual rebuild'
[[ -f $tmp/retries && $(wc -l < "$tmp/retries") -ge 2 ]] || fail 'watch did not retry'
[[ $(grep -c 'retrying' "$tmp/log") == 1 ]] || fail 'expected one contention message'
if grep -q 'mkdir:' "$tmp/log"; then fail 'repeated mkdir diagnostic'; fi
wait_published "$(git rev-parse 'main^{tree}')"
git branch -f '#keep.one' b
wait_published "$(git rev-parse 'b^{tree}')"
git branch -D '#keep.one' >/dev/null
wait_published "$(git rev-parse 'main^{tree}')"
printf ' keep-two\t\n  :a\n \t\n#keepXone\n' > "$tmp/expected"
cmp -s "$tmp/expected" "$record" || fail 'watch did not remove just the missing branch'
git branch -f '#keepXone' b
wait_published "$(git rev-parse 'b^{tree}')"
[[ $(grep -c '^Warning: .*#keep\.one' "$tmp/log") == 1 ]] || fail 'expected one warning naming the missing branch'
: > "$record"
wait_published "$(git rev-parse 'main^{tree}')"
git merge-base --is-ancestor "$published" seen || fail 'watch rewrote history'
printf 'a\nb\n' > "$record"
for ((i=0; i<100; i++)); do
  kill -0 "$pid" 2>/dev/null || break
  sleep .1
done
if kill -0 "$pid" 2>/dev/null; then fail 'watch did not exit after conflict'; fi
if wait "$pid"; then fail 'watch accepted conflict'; fi
pid=
[[ $(tip) == "$(remote_tip)" && $(git rev-parse 'seen^{tree}') == "$(git rev-parse 'main^{tree}')" ]] || fail 'watch published partial tree'
[[ $(git -C "$tmp/main" show :file) == $'base\ndirty' &&
   $(cat "$tmp/main/file") == $'base\ndirty\nunstaged' ]] || fail 'primary changes lost'
# The watcher can exclude the failed source and retry it in list order.
grep -q "^Seen conflict: .* b $(git rev-parse b)$" "$tmp/log" || fail 'wrong watch conflict'
printf 'a\n :b\t\n' > "$record"
rebuild || fail 'rebuild remainder'
[[ $(git rev-parse 'seen^{tree}') == "$(git rev-parse 'a^{tree}')" ]] || fail 'wrong remainder'
before=$(tip)
remote_before=$(remote_tip)
printf ' :a\t\n :#first\n b' > "$record"
cp "$record" "$tmp/expected"
if git seen rebuild --try a >"$tmp/log" 2>&1; then fail 'accepted conflicting retry'; fi
grep -q "^Seen conflict: .* b $(git rev-parse b)$" "$tmp/log" || fail 'retry did not fail at later source'
[[ $(tip) == "$before" && $(remote_tip) == "$remote_before" ]] || fail 'published failed retry'
# Resolve an earlier retry after another observation supersedes it.
read -r _ _ candidate branch source < "$tmp/main/.git/git-seen-conflict"
git -C "$tmp/main" merge-tree --write-tree "$candidate" "$source" > "$tmp/conflict" || [[ $? == 1 ]]
conflicted=$(head -1 "$tmp/conflict")
export GIT_INDEX_FILE="$tmp/resolution-index"
git read-tree "$conflicted"
put_file() {
  git update-index --add --cacheinfo "100644,$(printf '%s\n' "$1" | git hash-object -w --stdin),$2"
}
put_file '<<<<<<< remaining' file
markers=$(git write-tree)
put_file 'combined' file
resolved=$(git write-tree)
put_file 'unrelated' a
unrelated=$(git write-tree)
unset GIT_INDEX_FILE
resolve() { git seen resolve "$candidate" "$branch" "$source" "$1" >"$tmp/log" 2>&1; }
for invalid in "$conflicted" "$markers" "$unrelated" "$candidate" "${resolved:0:12}"; do
  if resolve "$invalid"; then fail "invalid resolution accepted: $invalid"; fi
done
printf 'b\na\n' > "$record"
if rebuild || resolve "$resolved"; then fail 'accepted reordered sources'; fi
grep -q '^Seen conflict: .* a ' "$tmp/main/.git/git-seen-conflict" || fail 'missing intervening conflict'
cp "$tmp/expected" "$record"
git -C "$tmp/b" switch -q --detach
git branch -f b main
if resolve "$resolved"; then fail 'accepted stale tip'; fi
git branch -f b "$source"
git -C "$tmp/b" switch -q b
resolve "$resolved" || fail 'could not resolve earlier retry'
cmp -s "$tmp/expected" "$record" || fail 'resolve edited list'
[[ $(tip) == "$before" && $(remote_tip) == "$remote_before" ]] || fail 'resolve published'
git gc --prune=now -q
GIT_COMMITTER_DATE='2001-01-01T00:00:00Z' git seen rebuild --try a >"$tmp/log" 2>&1 || fail 'resolution lost across timestamps'
[[ $(git rev-parse 'seen^{tree}') == "$resolved" && $(remote_tip) == "$remote_before" ]] || fail 'wrong retry result'
cmp -s "$tmp/expected" "$record" || fail 'retry edited list'
printf 'a\nb\n' > "$record"
before=$(tip)
rebuild || fail 'same-input rebuild'
[[ $(tip) == "$before" ]] || fail 'same-input rebuild advanced'
git seen watch >"$tmp/log" 2>&1 & pid=$!
wait_published "$resolved"
kill "$pid"
wait "$pid" || :
pid=
[[ $(git --git-dir="$tmp/origin" for-each-ref --format='%(refname)') == refs/heads/seen ]] || fail 'pushed extra refs'
git -C "$tmp/a" commit --allow-empty -qm 'Change prefix tip'
if rebuild || resolve "$resolved"; then fail 'reused stale resolution'; fi
read -r _ _ candidate branch source < "$tmp/main/.git/git-seen-conflict"
printf 'a\n:b\n' > "$record"
resolve "$resolved" || fail 'resolve newly excluded conflict'
git seen rebuild --try b >"$tmp/log" 2>&1 || fail 'retry newly excluded conflict'
cp "$tmp/expected" "$record"
before=$(tip)
remote_before=$(remote_tip)
if git seen rebuild --try b >"$tmp/log" 2>&1; then fail 'retried active source'; fi
git seen rebuild --try '#first' >"$tmp/log" 2>&1 || fail 'retry literal hash'
[[ $(git rev-parse seen^2^2) == "$(git rev-parse b)" &&
   $(git rev-parse seen^2~1^2) == "$(git rev-parse '#first')" ]] || fail 'wrong retry order'
cmp -s "$tmp/expected" "$record" || fail 'retry modified list'
[[ $(remote_tip) == "$remote_before" ]] || fail 'retry pushed'
git -C "$tmp/a" restore --source=main -- file
git -C "$tmp/a" commit -qam 'Resolve conflict'
git seen rebuild --try a >"$tmp/log" 2>&1 || fail 'retry after resolution'
[[ $(git rev-parse seen^2^2) == "$(git rev-parse b)" &&
   $(git rev-parse seen^2~1^2) == "$(git rev-parse a)" ]] || fail 'resolved branch out of order'
cmp -s "$tmp/expected" "$record" || fail 'retry removed label'
[[ $(remote_tip) == "$remote_before" ]] || fail 'resolved retry pushed'
# A divergent remote rejects publication without losing either result.
remote_before=$(remote_tip)
independent=$(git --git-dir="$tmp/origin" commit-tree "$remote_before^{tree}" -p "$remote_before" -m independent)
git --git-dir="$tmp/origin" update-ref refs/heads/seen "$independent" "$remote_before"
echo b > "$record"
if git seen watch > "$tmp/log" 2>&1; then fail 'divergent push accepted'; fi
grep -q '\[rejected\]' "$tmp/log" || fail 'missing push rejection'
[[ $(remote_tip) == "$independent" && $(git rev-parse 'seen^{tree}') == "$(git rev-parse 'b^{tree}')" ]] || fail 'lost remote or local result'
echo 'PASS: git seen rebuild and watch'
