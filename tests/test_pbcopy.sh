#!/usr/bin/env bash
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin" "$TMP/work"
ln -s "$ROOT/bin/pbcopy" "$TMP/bin/pbcopy"
cat > "$TMP/bin/xsel" <<'EOF'
#!/usr/bin/env bash
[[ "$*" == '--clipboard --input' ]] || exit 1
cat > "$CLIPBOARD_OUTPUT"
EOF
chmod +x "$TMP/bin/xsel"
export PATH="$TMP/bin:$PATH" CLIPBOARD_OUTPUT="$TMP/clipboard"

cd "$TMP/work"
export SSH_CONNECTION='192.0.2.1 1234 192.0.2.2 22'
unset TMUX
"$ROOT/bin/cppwd"
printf '%s\n' "$TMP/work" > "$TMP/expected"
cmp "$TMP/expected" "$TMP/clipboard"

export TMUX='isolated-test'
printf '\033[31mcolored\033[0m\n' | pbcopy
printf 'colored\n' > "$TMP/expected"
cmp "$TMP/expected" "$TMP/clipboard"
