#!/bin/bash
# Usage: lts-pending.sh <LTS branch, for example linux-7.4.y-mk>
# Prints the newest stable tag of the branch's series, or nothing when the
# branch already carries it.
set -euo pipefail

branch=$1
repo=${LINUX_REPO:-multikernel/linux}
stable=${STABLE_URL:-https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git}

[[ $branch =~ ^linux-([0-9]+\.[0-9]+)\.y-mk$ ]] || { echo "not an LTS branch name: $branch" >&2; exit 1; }
series=${BASH_REMATCH[1]}

makefile=$(curl -fsSL "https://raw.githubusercontent.com/$repo/$branch/Makefile")
sublevel=$(awk '$1 == "SUBLEVEL" { print $3; exit }' <<<"$makefile")
latest=$(git ls-remote --tags --refs "$stable" "v$series.*" | sed 's|.*refs/tags/||' | sort -V | tail -n 1)

[ -z "$latest" ] || [ "$latest" = "v$series.$sublevel" ] || echo "$latest"
