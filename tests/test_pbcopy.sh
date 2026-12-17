#!/usr/bin/env bash
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/home/work" "$TMP/home-other"
ln -s "$TMP/home" "$TMP/link"
export HOME="$TMP/link"
ln -s "$ROOT/bin/pbcopy" "$TMP/bin/pbcopy"
cat > "$TMP/bin/xsel" <<'EOF'
#!/usr/bin/env bash
[[ "$*" == '--clipboard --input' ]] || exit 1
cat > "$CLIPBOARD_OUTPUT"
EOF
chmod +x "$TMP/bin/xsel"
export PATH="$TMP/bin:$PATH" CLIPBOARD_OUTPUT="$TMP/clipboard"

export SSH_CONNECTION='192.0.2.1 1234 192.0.2.2 22'
unset TMUX
check_cppwd() {
  cd "$1"
  "$ROOT/bin/cppwd"
  printf '%s\n' "$2" > "$TMP/expected"
  diff -u "$TMP/expected" "$TMP/clipboard" || failed=1
}

failed=0
check_cppwd "$HOME" '~'
check_cppwd "$HOME/work" '~/work'
check_cppwd "$TMP/home-other" "$TMP/home-other"

export TMUX='isolated-test'
printf '\033[31mcolored\033[0m\n' | pbcopy
printf 'colored\n' > "$TMP/expected"
cmp "$TMP/expected" "$TMP/clipboard"
exit "$failed"
