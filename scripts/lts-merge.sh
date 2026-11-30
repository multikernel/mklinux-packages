#!/bin/bash
# Usage: lts-merge.sh <git dir> <branch> <stable tag>
# Merges the tag into the branch without a work tree and prints the merge
# commit. Moves no ref. Exits 2 after listing the paths when they conflict.
set -euo pipefail

export GIT_DIR=$1
branch=$2
tag=$3

ours=$(git rev-parse --verify "refs/heads/$branch^{commit}")
theirs=$(git rev-parse --verify "refs/tags/$tag^{commit}")

if git merge-base --is-ancestor "$theirs" "$ours"; then
	echo "$tag is already in $branch" >&2
	exit 1
fi

status=0
result=$(git merge-tree --write-tree --name-only --no-messages "$ours" "$theirs") || status=$?
case $status in
0)	;;
1)	echo "conflicts merging $tag into $branch:" >&2
	sed 1d <<<"$result" >&2
	exit 2 ;;
*)	exit "$status" ;;
esac

git commit-tree "$result" -p "$ours" -p "$theirs" -m "Merge tag '$tag' into $branch"
