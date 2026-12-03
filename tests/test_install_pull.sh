#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/bin"
fixture="$tmp/repo"
mkdir -p "$fixture/home"
cp "$root/install" "$fixture/install"
printf '%s\n' '# Test configuration' > "$fixture/home/.bashrc"
git init -q "$fixture"
git -C "$fixture" -c user.name=Test -c user.email=test@example.com commit --allow-empty -qm 'Test fixture'
git -C "$fixture" branch -M main
git -C "$fixture" branch base
git -C "$fixture" branch --set-upstream-to=base > /dev/null
cat > "$tmp/bin/git" <<'GIT'
#!/usr/bin/env bash
set -euo pipefail
if [[ ${3:-} == pull ]]; then
  printf '%s\n' "$*" >> "$HOME/git-pulls"
  if [[ ${PULL_CHANGE_REPO:-} == "${2:-}" ]]; then
    /usr/bin/git -C "$2" -c user.name=Test -c user.email=test@example.com commit --allow-empty -qm 'Pulled update'
  fi
  [[ ${GIT_PULL_FAIL_REPO:-} != "${2:-}" ]] || exit 1
  exit "${GIT_PULL_STATUS:-0}"
fi
exec /usr/bin/git "$@"
GIT
chmod +x "$tmp/bin/git"
export PATH="$tmp/bin:$PATH"

if GIT_PULL_STATUS=1 bash "$fixture/install" >"$tmp/output" 2>&1; then
  echo 'FAIL: install should stop when git pull fails' >&2
  exit 1
fi
[[ $(cat "$HOME/git-pulls") == "-C $fixture pull" ]]
[[ ! -e "$HOME/.bashrc" ]]

rm "$HOME/git-pulls"
bash "$fixture/install" --dry-run >"$tmp/output"
[[ ! -e "$HOME/git-pulls" ]]
[[ ! -e "$HOME/.bashrc" ]]

GIT_PULL_STATUS=1 bash "$fixture/install" --no-pull --no-nix >"$tmp/output"
[[ ! -e "$HOME/git-pulls" ]]
[[ $(readlink "$HOME/.bashrc") == "$fixture/home/.bashrc" ]]

# A non-main branch with an upstream is not pulled.
git -C "$fixture" checkout -q -b feature
git -C "$fixture" branch --set-upstream-to=base > /dev/null
rm "$HOME/.bashrc"
GIT_PULL_STATUS=1 bash "$fixture/install" --no-nix >"$tmp/output"
[[ ! -e "$HOME/git-pulls" ]]
[[ $(readlink "$HOME/.bashrc") == "$fixture/home/.bashrc" ]]
grep -qF 'SKIP: git pull (current branch is not main)' "$tmp/output"

git -C "$fixture" checkout -q main
git -C "$fixture" branch --unset-upstream
rm "$HOME/.bashrc"
GIT_PULL_STATUS=1 bash "$fixture/install" >"$tmp/output"
[[ ! -e "$HOME/git-pulls" ]]
[[ $(readlink "$HOME/.bashrc") == "$fixture/home/.bashrc" ]]
grep -qF 'SKIP: git pull (current branch has no upstream)' "$tmp/output"

# Exercise system argument parsing without touching system destinations.
cat > "$tmp/bin/uname" <<'UNAME'
#!/usr/bin/env bash
echo Darwin
UNAME
chmod +x "$tmp/bin/uname"
GIT_PULL_STATUS=1 bash "$fixture/install" --system >"$tmp/output"
grep -qF 'SKIP: git pull (current branch has no upstream)' "$tmp/output"
GIT_PULL_STATUS=1 bash "$fixture/install" --system --no-pull >"$tmp/output"
GIT_PULL_STATUS=1 bash "$fixture/install" --system --no-pull --dry-run >"$tmp/output"
GIT_PULL_STATUS=1 bash "$fixture/install" --system --dry-run --no-pull >"$tmp/output"
[[ ! -e "$HOME/git-pulls" ]]

echo 'PASS: install stops on pull failure and skips pull off main, without an upstream, during dry-run, or with no-pull'

# Cache tests use only fixture hooks and a temporary HOME, never real installers.
rm "$tmp/bin/uname"
export HOME="$tmp/cache-home" XDG_STATE_HOME="$tmp/state"
mkdir -p "$HOME"
fixture="$tmp/cache-repo"
mkdir -p "$fixture/home" "$fixture/nix"
cp "$root/install" "$fixture/install"
printf 'private.d/\nnix/local.env\n' > "$fixture/.gitignore"
printf 'test\n' > "$fixture/home/.cache-test"
cat > "$fixture/install-extra" <<'EXTRA'
if [[ $DRY_RUN == false ]]; then
  echo "$DOTPATH:$NO_NIX" >> "$HOME/runs"
  if [[ ${FAIL_INSTALL:-} == "$DOTPATH" ]]; then
    exit 1
  fi
fi
EXTRA
commit_fixture() {
  git -C "$1" add .
  git -C "$1" -c user.name=Test -c user.email=test@example.com commit -qm "${2:-Fixture}"
}
init_fixture() {
  git init -q "$1"
  commit_fixture "$1"
  git -C "$1" branch -M main
  git -C "$1" branch base
  git -C "$1" branch --set-upstream-to=base > /dev/null
}
run_install() {
  bash "$fixture/install" "$@" > "$tmp/output" 2>&1
}
expect_runs() {
  [[ $(wc -l < "$HOME/runs") -eq $1 ]] || {
    cat "$tmp/output" >&2
    echo "FAIL: expected $1 install runs" >&2
    exit 1
  }
}
init_fixture "$fixture"
run_install --dry-run
[[ ! -e "$XDG_STATE_HOME" && ! -e "$HOME/runs" ]]
run_install
expect_runs 1
run_install
expect_runs 1
grep -qF "SKIP: installation unchanged ($fixture)" "$tmp/output"
[[ $(wc -l < "$HOME/git-pulls") -eq 2 ]]
run_install --force
expect_runs 2
run_install
expect_runs 2
run_install --no-nix
expect_runs 3
run_install --no-nix
expect_runs 3
run_install
expect_runs 4
run_install --dry-run
run_install
expect_runs 4

# HEAD, unstaged/staged changes, untracked files, and known ignored Nix input.
git -C "$fixture" -c user.name=Test -c user.email=test@example.com commit --allow-empty -qm Update
run_install
expect_runs 5
echo changed >> "$fixture/home/.cache-test"
run_install
run_install
expect_runs 7
git -C "$fixture" add home/.cache-test
run_install
expect_runs 8
git -C "$fixture" restore --staged --worktree home/.cache-test
run_install
expect_runs 9
touch "$fixture/untracked"
run_install
expect_runs 10
rm "$fixture/untracked"
run_install
expect_runs 11
echo 'TEST=1' > "$fixture/nix/local.env"
run_install
expect_runs 12
run_install
expect_runs 12

# A forced failed rerun invalidates the old success even at unchanged HEAD.
if FAIL_INSTALL="$fixture" run_install --force; then
  echo 'FAIL: failed fixture hook should stop install' >&2
  exit 1
fi
expect_runs 13
run_install
expect_runs 14
run_install
expect_runs 14

# A link conflict must fail and retry after the conflict is removed.
rm "$HOME/.cache-test"
echo conflict > "$HOME/.cache-test"
if run_install --force; then
  echo 'FAIL: link conflict should prevent success' >&2
  exit 1
fi
expect_runs 15
rm "$HOME/.cache-test"
run_install
expect_runs 16

# Independent child identity and pulls, including when the parent skips.
child="$fixture/private.d"
mkdir -p "$child/home"
ln -s ../install "$child/install"
cp "$fixture/install-extra" "$child/install-extra"
printf child > "$child/home/.child-test"
init_fixture "$child"
run_install
expect_runs 17
grep -qF "SKIP: installation unchanged ($fixture)" "$tmp/output"
run_install
expect_runs 17
tail -n 2 "$HOME/git-pulls" > "$tmp/pulls"
printf -- '-C %s pull\n-C %s pull\n' "$fixture" "$child" > "$tmp/expected-pulls"
cmp "$tmp/expected-pulls" "$tmp/pulls"
git -C "$child" -c user.name=Test -c user.email=test@example.com commit --allow-empty -qm Update
run_install
expect_runs 18
echo dirty >> "$child/home/.child-test"
run_install
expect_runs 19
grep -qF "SKIP: installation unchanged ($fixture)" "$tmp/output"
git -C "$child" restore home/.child-test
run_install
expect_runs 20
echo '# Shared installer update' >> "$fixture/install"
run_install
expect_runs 22
commit_fixture "$fixture" 'Installer update'
run_install
expect_runs 23
grep -qF "SKIP: installation unchanged ($child)" "$tmp/output"
pulls_before=$(wc -l < "$HOME/git-pulls")
run_install --force --no-pull --no-nix
[[ $(wc -l < "$HOME/git-pulls") -eq $pulls_before ]]
expect_runs 25
tail -n 2 "$HOME/runs" > "$tmp/runs"
printf '%s:true\n%s:true\n' "$fixture" "$child" > "$tmp/expected-runs"
cmp "$tmp/expected-runs" "$tmp/runs"
pulls_before=$(wc -l < "$HOME/git-pulls")
run_install --dry-run --force
[[ $(wc -l < "$HOME/git-pulls") -eq $pulls_before ]]
expect_runs 25
if FAIL_INSTALL="$child" run_install --force; then
  echo 'FAIL: child failure should fail parent' >&2
  exit 1
fi
expect_runs 27
run_install
expect_runs 29
run_install
expect_runs 29

# Canonical aliases share state; a different checkout path cannot reuse it.
ln -s "$fixture" "$tmp/repo-alias"
bash "$tmp/repo-alias/install" --no-pull > "$tmp/output"
expect_runs 29
other="$tmp/other-repo"
git clone -q "$fixture" "$other"
rm "$HOME/.cache-test"
bash "$other/install" --no-pull > "$tmp/output"
expect_runs 30

# A pull that changes HEAD must invalidate the decision in the same invocation.
rm "$HOME/.cache-test"
PULL_CHANGE_REPO="$fixture" run_install
expect_runs 31
if GIT_PULL_FAIL_REPO="$child" run_install; then
  echo 'FAIL: child pull failure should fail even when parent skips' >&2
  exit 1
fi
grep -qF "SKIP: installation unchanged ($fixture)" "$tmp/output"
expect_runs 31
HOME_MANAGER_USER=another-user run_install
expect_runs 33
HOME_MANAGER_USER=another-user run_install
expect_runs 33

echo 'PASS: install cache tracks success, inputs, options, repository paths, and independent children'

# Exercise warning handling through the real install-extra with safe stubs.
fixture="$tmp/warnings-repo"
mkdir -p "$fixture/scripts" "$fixture/nix"
cp "$root/install" "$root/install-extra" "$fixture/"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fixture/scripts/install-nvm"
cat > "$fixture/nix/apply" <<'APPLY'
#!/usr/bin/env bash
echo apply >> "$HOME/applies"
exit "${APPLY_STATUS:-0}"
APPLY
chmod +x "$fixture/nix/apply"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/bin/nix"
chmod +x "$tmp/bin/nix"
init_fixture "$fixture"
if APPLY_STATUS=1 run_install; then
  echo 'FAIL: Nix warning should prevent success' >&2
  exit 1
fi
grep -qF 'WARNING: nix/apply failed' "$tmp/output"
run_install
run_install
[[ $(wc -l < "$HOME/applies") -eq 2 ]]

# A restricted fixture PATH hides host Nix and exposes only a stub Vim.
plugin_bin="$tmp/plugin-bin"
mkdir -p "$plugin_bin"
for tool in bash git dirname uname cat readlink mkdir ln rm mktemp mv; do
  ln -s "$(command -v "$tool")" "$plugin_bin/$tool"
done
printf '#!/usr/bin/env bash\nexit 0\n' > "$plugin_bin/vim"
chmod +x "$plugin_bin/vim"
cat > "$fixture/install-vim-plugins" <<'PLUGIN'
echo plugin >> "$HOME/plugins"
exit "${PLUGIN_STATUS:-0}"
PLUGIN
commit_fixture "$fixture" 'Plugin fixture'
if PATH="$plugin_bin" PLUGIN_STATUS=1 run_install; then
  echo 'FAIL: plugin warning should prevent success' >&2
  exit 1
fi
grep -qF 'WARNING: vim plugin installation failed' "$tmp/output"
PATH="$plugin_bin" run_install
PATH="$plugin_bin" run_install
[[ $(wc -l < "$HOME/plugins") -eq 2 ]]
echo 'PASS: Nix and plugin warnings fail install and retry without caching incomplete results'
