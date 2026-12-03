#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Theme colors are generated and untracked; use visible markers instead.
mkdir -p "$TMP/dot/theme/generated"
cat > "$TMP/dot/theme/generated/bash-prompt.bash" << 'COLORS'
_PROMPT_GIT_CLEAN='<clean>'
_PROMPT_GIT_DIRTY='<dirty>'
_PROMPT_GIT_STAGED='<staged>'
_PROMPT_GIT_MIXED='<mixed>'
_PROMPT_GIT_GONE='<gone>'
_PROMPT_TIME='<time>'
_PROMPT_RESET=''
COLORS
sed 's/^/typeset -g /' "$TMP/dot/theme/generated/bash-prompt.bash" > "$TMP/dot/theme/generated/zsh-prompt.zsh"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com
repo="$TMP/repo"
git init -q -b main "$repo"
echo base > "$repo/file"
git -C "$repo" add file
git -C "$repo" commit -q -m base

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# Print the Git part of the prompt for the given shell and directory.
git_part() {
  local shell=$1 dir=$2 prompt
  if [[ $shell == bash ]]; then
    prompt=$(cd "$dir" && DOTPATH="$TMP/dot" bash --norc -c \
      "source '$ROOT/home/.bash.d/prompt.bash'; _prompt_command; printf '%s' \"\$PS1\"")
  else
    prompt=$(cd "$dir" && DOTPATH="$TMP/dot" zsh -f -c \
      "source '$ROOT/home/.zsh.d/prompt.zsh'; _prompt_command_zsh; print -rn -- \"\$PROMPT\"")
  fi
  # Keep only "<color>(branch ...)"; zsh wraps the color as %F{...}.
  prompt=${prompt//%B%F\{/}
  prompt=${prompt//\}/}
  grep -oE '<(clean|dirty|staged|mixed|gone)>\([^)]*\)' <<< "$prompt" || printf 'none'
}

expect() {
  local dir=$1 expected=$2 shell actual
  for shell in bash zsh; do
    command -v "$shell" > /dev/null 2>&1 || continue
    actual=$(git_part "$shell" "$dir")
    [[ $actual == "$expected" ]] || fail "$shell in ${dir#"$TMP"/}: expected '$expected', got '$actual'"
  done
}

expect "$TMP" 'none'
expect "$repo" '<clean>(main)'
echo change >> "$repo/file"
expect "$repo" '<dirty>(main *)'
git -C "$repo" add file
expect "$repo" '<staged>(main +)'
echo again >> "$repo/file"
expect "$repo" '<mixed>(main * +)'
git -C "$repo" commit -q -am second

# Untracked files do not mark the tree dirty.
echo new > "$repo/untracked"
expect "$repo" '<clean>(main)'
rm "$repo/untracked"

# Divergence from the locally known upstream.
git clone -q --bare "$repo" "$TMP/remote.git"
git -C "$repo" remote add origin "$TMP/remote.git"
git -C "$repo" fetch -q origin
git -C "$repo" branch -q --set-upstream-to=origin/main
expect "$repo" '<clean>(main)'
git -C "$repo" commit -q --allow-empty -m ahead
expect "$repo" '<clean>(main +1)'
git -C "$repo" reset -q --hard HEAD~2
expect "$repo" '<clean>(main -1)'
git -C "$repo" commit -q --allow-empty -m diverge
expect "$repo" '<clean>(main +1-1)'

# Detached HEAD shows the abbreviated commit.
git -C "$repo" checkout -q --detach
expect "$repo" "<clean>($(git -C "$repo" rev-parse --short HEAD))"
git -C "$repo" checkout -q main

# Conflicted paths count as both unstaged and staged.
git -C "$repo" checkout -q -b other
echo other > "$repo/file"
git -C "$repo" commit -q -am other
git -C "$repo" checkout -q main
echo main > "$repo/file"
git -C "$repo" commit -q -am main
git -C "$repo" merge -q other > /dev/null 2>&1 || true
expect "$repo" '<mixed>(main +2-1 * +)'

# A locally missing upstream grays the segment but preserves change markers.
git -C "$repo" merge --abort
git -C "$repo" update-ref -d refs/remotes/origin/main
expect "$repo" '<gone>(main)'
echo change >> "$repo/file"
expect "$repo" '<gone>(main *)'
git -C "$repo" add file
expect "$repo" '<gone>(main +)'
echo again >> "$repo/file"
expect "$repo" '<gone>(main * +)'

# No configured upstream keeps the ordinary working tree color.
git -C "$repo" branch --unset-upstream
expect "$repo" '<mixed>(main * +)'

# Render real interactive prompts with generated colors in a disposable home.
mkdir -p "$TMP/render/theme" "$TMP/home" "$TMP/prompt % space"
cp "$ROOT/theme/sync" "$ROOT/theme/colors.sh" "$TMP/render/theme/"
HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" bash "$TMP/render/theme/sync" > /dev/null
python3 - "$ROOT" "$TMP" <<'PYTHON'
import datetime
import os
import re
import shlex
import shutil
import subprocess
import sys
import time

root, tmp = sys.argv[1:]
env = dict(os.environ, HOME=tmp + '/home', DOTPATH=tmp + '/render',
           TZ='UTC-9', TERM='xterm-256color')
os.environ['TZ'] = env['TZ']
time.tzset()
ansi = re.compile(r'\x1b\[[0-9;]*[A-Za-z]')
for shell, args, hook, variable, native in (
    ('bash', ['--noprofile', '--norc', '-i'], '_prompt_command', 'PS1', r'\t'),
    ('zsh', ['-dfi'], '_prompt_command_zsh', 'PROMPT', '%D{%H:%M:%S}'),
):
    if not shutil.which(shell):
        print('SKIP: interactive timestamp rendering in ' + shell)
        continue
    prompt_file = root + '/home/.' + shell + '.d/prompt.' + ('bash' if shell == 'bash' else 'zsh')
    setup = 'source ' + repr(root + '/home/.shell.d/prompt.sh') + '; source ' + repr(prompt_file)
    before = datetime.datetime.now().strftime('%H:%M:%S')
    result = subprocess.run([shell] + args, input=setup + '\nfalse\ntrue\nptime\nfalse\ntrue\nptime\nexit\n',
                            text=True, capture_output=True, env=env,
                            cwd=tmp + '/prompt % space', check=True)
    after = datetime.datetime.now().strftime('%H:%M:%S')
    rendered = ansi.sub('', result.stderr)
    prompts = re.findall(r'(?:\[(\d{2}:\d{2}:\d{2})\] )?(✘ )?' + re.escape('.../' + os.path.basename(tmp) + '/prompt % space'), rendered)
    assert len(prompts) == 7, (shell, rendered)
    assert [failed for _, failed in prompts] == ['', '✘ ', '', '', '✘ ', '', ''], (shell, prompts)
    assert [bool(stamp) for stamp, _ in prompts] == [False, False, False, True, True, True, False], (shell, prompts)
    assert all(before <= stamp <= after if before <= after else stamp >= before or stamp <= after
               for stamp, _ in prompts if stamp), (shell, before, prompts, after)
    # Grey is explicitly non-bold, and reset before the status/path segment.
    color = '\x1b[0;38;2;170;170;170m' if shell == 'bash' else '\x1b[0m\x1b[38;2;170;170;170m'
    assert len(re.findall(re.escape(color) + r'\[\d{2}:\d{2}:\d{2}\]\x1b\[', result.stderr)) == 3, (shell, repr(result.stderr))
    # Keep native expansion and nonprinting width markers in the prompt value.
    raw = subprocess.run([shell] + (['--norc', '-c'] if shell == 'bash' else ['-f', '-c']) +
                         [setup + '; ptime; ' + hook + '; printf "%s" "$' + variable + '"'],
                         text=True, capture_output=True, env=env,
                         cwd=tmp + '/prompt % space', check=True).stdout
    prefix = r'\[\e[0;38;2;170;170;170m\][' + native + r']\[\e[0m\] ' if shell == 'bash' else '%b%F{#aaaaaa}[' + native + ']%f '
    assert raw.startswith(prefix), (shell, raw)
    default = subprocess.run([shell] + (['--norc', '-c'] if shell == 'bash' else ['-f', '-c']) +
                             [setup + '; ' + hook + '; printf "%s" "$' + variable + '"'],
                             text=True, capture_output=True, env=env,
                             cwd=tmp + '/prompt % space', check=True).stdout
    assert raw == prefix + default, (shell, raw, default)
    # A child shell started while enabled must still begin with timestamps hidden.
    child_command = [shell] + (['--norc', '-c'] if shell == 'bash' else ['-f', '-c']) + [
        setup + '; ' + hook + '; printf "%s" "$' + variable + '"']
    child = subprocess.run([shell, '-c', setup + '; ptime; ' +
                            ' '.join(shlex.quote(arg) for arg in child_command)],
                           text=True, capture_output=True, env=env,
                           cwd=tmp + '/prompt % space', check=True).stdout
    assert child == default, (shell, child, default)
    print('PASS: default-hidden timestamp toggle, grey, path and previous status in ' + shell)
PYTHON

echo 'PASS: prompt Git status matches expected markers in Bash and Zsh'
