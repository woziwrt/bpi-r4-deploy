#!/bin/bash
# Publish the releases staged by scripts/release-stage.sh, without ever taking
# a release down:
#
#   GH_REPO=<owner>/<repo> scripts/release-publish.sh <stage-dir>
#
# For every staged tag, in the staged order:
#   1. the staged files are checked against their checksums (an artifact that
#      arrived damaged is not published)
#   2. a release that does not exist yet is created, at the built commit
#   3. an existing release is updated in place:
#      a. every new file is uploaded next to the old one, under a temporary
#         name, and its size checked - the old files stay downloadable the
#         whole time, and a failed upload changes nothing
#      b. only then each old file is replaced: delete, rename the new one
#         (about a second per file)
#      c. files the new build no longer has are deleted (not with keep-old)
#      d. the tag is moved to the built commit, title and description updated
#
# Environment:
#   GH_REPO   owner/repo (gh reads it too); GH_TOKEN for gh in a workflow
#   NOTE      optional text for the descriptions, e.g. how it was tested
#   DRY_RUN=1 only print what would change (reads the real releases)
set -euo pipefail
shopt -u patsub_replacement 2>/dev/null || true # keep & literal in ${x//a/b}

die() { echo "release-publish: $*" >&2; exit 1; }

STAGE=${1:?usage: GH_REPO=owner/repo $0 <stage-dir>}
: "${GH_REPO:?set GH_REPO=owner/repo}"
export GH_REPO
DRY_RUN=${DRY_RUN:-}
NOTE=${NOTE:-}
SUFFIX=upload-${GITHUB_RUN_ID:-local}

[ -f "$STAGE/commit" ] && [ -f "$STAGE/order" ] || die "$STAGE is not a release stage"
SHA=$(cat "$STAGE/commit")
SHORT=${SHA:0:7}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# a change to GitHub; DRY_RUN only prints it
write() {
	if [ -n "$DRY_RUN" ]; then
		echo "    DRY_RUN: $*"
	else
		"$@"
	fi
}

# uploads go over the network for minutes; GitHub drops one now and then
retry() {
	local n
	for n in 1 2 3; do
		"$@" && return 0
		echo "    attempt $n failed: $*" >&2
		sleep $((n * 15))
	done
	return 1
}

# id, size and name of every file of a release, one per line
assets() {
	gh api "repos/$GH_REPO/releases/tags/$1" --jq '.assets[] | [.id, .size, .name] | @tsv'
}

render() {
	local tag=$1 text first note=""
	text=$(tail -n +3 "$STAGE/$tag.md")
	first=$(ls "$STAGE/$tag" | head -n 1)
	[ -z "$NOTE" ] || note=" – $NOTE"
	text=${text//@COMMIT@/$SHA}
	text=${text//@SHORT@/$SHORT}
	text=${text//@FILE@/$first}
	text=${text//@NOTE@/$note}
	printf '%s\n' "$text"
}

publish_tag() {
	local tag=$1 dir="$STAGE/$1" title notes f name id size have
	echo ">>> $tag ($(ls "$dir" | wc -l | tr -d ' ') files, commit $SHORT)"

	(cd "$dir" && sha256sum --quiet -c "../$tag.sha256") ||
		die "$tag: the staged files do not match their checksums"
	title=$(head -n 1 "$STAGE/$tag.md")
	notes="$TMP/$tag.notes"
	render "$tag" > "$notes"

	if ! gh api "repos/$GH_REPO/releases/tags/$tag" --silent 2>/dev/null; then
		echo "    new release"
		# a tag left behind without its release would keep its old commit
		if gh api "repos/$GH_REPO/git/ref/tags/$tag" --silent 2>/dev/null; then
			write gh api -X PATCH "repos/$GH_REPO/git/refs/tags/$tag" -f sha="$SHA" -F force=true --silent
		fi
		write retry gh release create "$tag" "$dir"/* --target "$SHA" \
			--title "$title" --notes-file "$notes" --latest=false
		return
	fi

	# a. upload everything under temporary names
	mkdir -p "$TMP/$tag"
	for f in "$dir"/*; do
		name=$(basename "$f")
		ln -s "$(cd "$dir" && pwd)/$name" "$TMP/$tag/$name.$SUFFIX"
		echo "    upload $name"
		write retry gh release upload "$tag" "$TMP/$tag/$name.$SUFFIX" --clobber
	done
	if [ -z "$DRY_RUN" ]; then
		have=$(assets "$tag")
		for f in "$dir"/*; do
			name=$(basename "$f")
			size=$(wc -c < "$f" | tr -d ' ')
			echo "$have" | awk -F'\t' -v n="$name.$SUFFIX" -v s="$size" '$3 == n && $2 == s { ok = 1 } END { exit !ok }' ||
				die "$tag: $name did not arrive whole; the old files are untouched"
		done
	fi

	# b. replace the old files, one at a time
	have=$(assets "$tag")
	for f in "$dir"/*; do
		name=$(basename "$f")
		id=$(echo "$have" | awk -F'\t' -v n="$name" '$3 == n { print $1 }')
		[ -z "$id" ] || write gh api -X DELETE "repos/$GH_REPO/releases/assets/$id" --silent
		id=$(echo "$have" | awk -F'\t' -v n="$name.$SUFFIX" '$3 == n { print $1 }')
		if [ -n "$id" ]; then
			write gh api -X PATCH "repos/$GH_REPO/releases/assets/$id" -f name="$name" --silent
		else
			[ -n "$DRY_RUN" ] || die "$tag: uploaded $name.$SUFFIX is gone"
			echo "    DRY_RUN: rename $name.$SUFFIX to $name"
		fi
	done

	# c. files the new build does not have (and uploads of an aborted run)
	have=$(assets "$tag")
	echo "$have" | while IFS=$'\t' read -r id size name; do
		[ -n "$name" ] || continue
		case $name in
		*.upload-*) ;;
		*)
			[ ! -e "$dir/$name" ] || continue
			if [ -f "$STAGE/$tag.keep-old" ]; then
				echo "    keep old $name"
				continue
			fi
			;;
		esac
		echo "    delete $name"
		write gh api -X DELETE "repos/$GH_REPO/releases/assets/$id" --silent
	done

	# d. tag, title, description
	write gh api -X PATCH "repos/$GH_REPO/git/refs/tags/$tag" -f sha="$SHA" -F force=true --silent
	write gh release edit "$tag" --title "$title" --notes-file "$notes"
	[ -z "$DRY_RUN" ] || sed 's/^/    | /' "$notes"
}

while read -r tag; do
	[ -n "$tag" ] || continue
	[ -d "$STAGE/$tag" ] || die "$tag is in $STAGE/order but not staged"
	publish_tag "$tag"
done < "$STAGE/order"
echo ">>> published: $(tr '\n' ' ' < "$STAGE/order")"
