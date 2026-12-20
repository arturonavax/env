#!/usr/bin/env bash
set -euo pipefail
installer=$(cd "$(dirname "$0")/.." && pwd)/scripts/install_pyenv.sh
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export HOME="$work/test home"
mkdir -p "$HOME/.pyenv/versions" "$work/bin"
touch "$HOME/.pyenv/versions/keep"
if bash "$installer"; then exit 1; fi
test -f "$HOME/.pyenv/versions/keep"
mv "$HOME/.pyenv" "$HOME/saved"
printf '#!/bin/sh\nexit 23\n' > "$work/bin/git"
chmod +x "$work/bin/git"
if PATH="$work/bin:$PATH" bash "$installer"; then exit 1; fi
test ! -e "$HOME/.pyenv"
mkdir -p "$HOME/.pyenv/bin"
touch "$HOME/.pyenv/bin/pyenv" "$HOME/.local/bin/pyenv"
chmod +x "$HOME/.pyenv/bin/pyenv"
if bash "$installer"; then exit 1; fi
test ! -L "$HOME/.local/bin/pyenv"
mv "$HOME/.local/bin/pyenv" "$HOME/original"
bash "$installer"
bash "$installer"
test -x "$HOME/.local/bin/pyenv"
