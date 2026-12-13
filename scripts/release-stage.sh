#!/bin/bash
# Put the files of one release into a staging directory, which the build
# workflows upload as their artifact and scripts/release-publish.sh turns
# into the public release (in the same run, or later from a tested run).
#
#   scripts/release-stage.sh <stage-dir> <tag> <file>...
#
# Run from the root of the checkout that was built.
#
# The stage directory gets, per tag:
#   <tag>/          the files, under their own names
#   <tag>.sha256    their checksums, checked again before publishing
#   <tag>.md        the description template releases/<tag>.md
#   <tag>.keep-old  only with KEEP_OLD=1: older files stay in the release
# and once: commit (the commit the files were built from) and order (the
# tags in the order they were staged, which is the order they are published).
#
# EXPECT=<n> fails unless exactly n files are given (a glob that matched
# more, or nothing, e.g. the SDK or the wifimgr APK).
set -euo pipefail

die() { echo "release-stage: $*" >&2; exit 1; }

[ $# -ge 3 ] || die "usage: $0 <stage-dir> <tag> <file>..."
STAGE=$1
TAG=$2
shift 2

REPO=$(cd "$(dirname "$0")/.." && pwd)
TEMPLATE="$REPO/releases/$TAG.md"
[ -f "$TEMPLATE" ] || die "$TAG: no description in releases/$TAG.md"
if [ -n "${EXPECT:-}" ] && [ $# -ne "$EXPECT" ]; then
	die "$TAG: expected $EXPECT file(s), got $#: $*"
fi
[ ! -e "$STAGE/$TAG" ] || die "$TAG: staged twice"

mkdir -p "$STAGE/$TAG"
for f in "$@"; do
	# an unmatched glob stays a literal pattern: that is a missing file
	[ -f "$f" ] || die "$TAG: missing file: $f"
	[ -s "$f" ] || die "$TAG: empty file: $f"
	name=$(basename "$f")
	[ ! -e "$STAGE/$TAG/$name" ] || die "$TAG: two files named $name"
	# a hard link costs no disk space; the images are hundreds of MB each
	ln "$f" "$STAGE/$TAG/$name" 2>/dev/null || cp "$f" "$STAGE/$TAG/$name"
done

(cd "$STAGE/$TAG" && sha256sum -- *) > "$STAGE/$TAG.sha256"
cp "$TEMPLATE" "$STAGE/$TAG.md"
[ -z "${KEEP_OLD:-}" ] || touch "$STAGE/$TAG.keep-old"

# the commit of the tree that was built: the current directory. The workflow
# may build an older commit (repo_commit) and run this script, with the
# descriptions, from a checkout of the dispatched branch.
commit=$(git rev-parse HEAD)
if [ -f "$STAGE/commit" ] && [ "$(cat "$STAGE/commit")" != "$commit" ]; then
	die "$TAG: the stage already holds files of commit $(cat "$STAGE/commit")"
fi
echo "$commit" > "$STAGE/commit"
echo "$TAG" >> "$STAGE/order"
echo ">>> staged $TAG: $# file(s)"
