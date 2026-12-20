#!/usr/bin/env bash
# Install pyenv and its companion plugins without replacing existing environments.
set -euo pipefail

root="${HOME:?}/.pyenv"
bin="$HOME/.local/bin"
target="$root/bin/pyenv"
mkdir -p "$bin"

if [[ -e $bin/pyenv || -L $bin/pyenv ]]; then
    if [[ ! -L $bin/pyenv || $(readlink "$bin/pyenv") != "$target" ]]; then
        echo "Refusing to replace an unrelated $bin/pyenv" >&2
        exit 1
    fi
fi

checkout() {
    local repo=$1 revision=$2 dest=$3
    git init -q "$dest"
    git -C "$dest" remote add origin "https://github.com/pyenv/$repo.git"
    git -C "$dest" -c http.lowSpeedLimit=1 -c http.lowSpeedTime=30 \
        fetch -q --no-tags --depth=1 origin "$revision"
    [[ $(git -C "$dest" rev-parse FETCH_HEAD) == "$revision" ]]
    git -C "$dest" checkout -q -b master "$revision"
}

if [[ ! -x $target ]]; then
    if [[ -e $root || -L $root ]]; then
        echo "Incomplete $root. Back up your Python versions and repair the directory before retrying." >&2
        exit 1
    fi
    export GIT_TERMINAL_PROMPT=0
    stage=$(mktemp -d "$HOME/.pyenv-install.XXXXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    # pyenv v2.8.15 and pinned companion revisions.
    checkout pyenv 03ffc48ef3cd33808899773df586f3cc7f74470a "$stage/pyenv"
    checkout pyenv-doctor bad83e51e1409665de6cb37537cfc1e02e154bec "$stage/pyenv/plugins/pyenv-doctor"
    checkout pyenv-update 4c536d76f9fe1a2a7f528b2aa1f609d7e64b2a28 "$stage/pyenv/plugins/pyenv-update"
    checkout pyenv-virtualenv 7d821a62d6eeae21a451141c41898be1ed4ed147 "$stage/pyenv/plugins/pyenv-virtualenv"
    [[ -x $stage/pyenv/bin/pyenv ]]
    mv -n "$stage/pyenv" "$root"
    [[ -x $target ]]
fi
if [[ ! -L $bin/pyenv ]]; then
    ln -s "$target" "$bin/pyenv"
fi
echo "pyenv ready at $target"
