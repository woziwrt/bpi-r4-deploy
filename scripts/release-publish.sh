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
#         name (upload-<run>.<name>), and checked: complete, right size. The
#         old files stay downloadable the whole time; a failed upload
#         changes nothing
#      b. the tag is moved to the built commit (GitHub may refuse that to the
#         workflow token when the commits in between change .github/workflows:
#         then only a warning, the description names the commit anyway)
#      c. each old file is renamed away (old-<run>.<name>) and the new one
#         renamed to its name: well under a second without the file
#      d. the old files, files the new build no longer has (not with
#         keep-old) and leftovers of an aborted run are deleted
#      e. title and description are updated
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
RUN=${GITHUB_RUN_ID:-local}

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

# id, size, state and name of every file of a release, one per line
assets() {
	local id
	id=$(gh api "repos/$GH_REPO/releases/tags/$1" --jq .id)
	gh api --paginate "repos/$GH_REPO/releases/$id/assets?per_page=100" \
		--jq '.[] | [.id, .size, .state, .name] | @tsv'
}

# the id of the file <name> in the asset list $2
asset_id() {
	echo "$2" | awk -F'\t' -v n="$1" '$4 == n { print $1 }'
}

render() {
	local tag=$1 text first note=""
	text=$(tail -n +3 "$STAGE/$tag.md")
	first=$(find "$STAGE/$tag" -type f | sed "s|.*/||" | sort | head -n 1)
	[ -z "$NOTE" ] || note=" – $NOTE"
	text=${text//@COMMIT@/$SHA}
	text=${text//@SHORT@/$SHORT}
	text=${text//@FILE@/$first}
	text=${text//@NOTE@/$note}
	printf '%s\n' "$text"
}

publish_tag() {
	local tag=$1 dir="$STAGE/$1" title notes f name id size have
	echo ">>> $tag ($(find "$dir" -type f | wc -l | tr -d ' ') files, commit $SHORT)"

	(cd "$dir" && sha256sum --quiet -c "../$tag.sha256") ||
		die "$tag: the staged files do not match their checksums"
	title=$(head -n 1 "$STAGE/$tag.md")
	notes="$TMP/$tag.notes"
	render "$tag" > "$notes"

	if ! gh api "repos/$GH_REPO/releases/tags/$tag" --silent 2>/dev/null; then
		echo "    new release"
		# A tag without a release (a fork copies the tags, not the releases)
		# would keep its old commit: drop it, the release creates it anew.
		if gh api "repos/$GH_REPO/git/ref/tags/$tag" --silent 2>/dev/null; then
			write retry gh api -X DELETE "repos/$GH_REPO/git/refs/tags/$tag" --silent
		fi
		write retry gh release create "$tag" "$dir"/* --target "$SHA" \
			--title "$title" --notes-file "$notes" --latest=false
		return
	fi

	# a. upload everything under temporary names, then check it arrived
	mkdir -p "$TMP/$tag"
	for f in "$dir"/*; do
		name=$(basename "$f")
		# a prefix, not a suffix: the extension decides the content type
		ln -s "$(cd "$dir" && pwd)/$name" "$TMP/$tag/upload-$RUN.$name"
		echo "    upload $name"
		write retry gh release upload "$tag" "$TMP/$tag/upload-$RUN.$name" --clobber
	done
	if [ -z "$DRY_RUN" ]; then
		have=$(assets "$tag")
		for f in "$dir"/*; do
			name=$(basename "$f")
			size=$(wc -c < "$f" | tr -d ' ')
			echo "$have" | awk -F'\t' -v n="upload-$RUN.$name" -v s="$size" \
				'$4 == n && $2 == s && $3 == "uploaded" { ok = 1 } END { exit !ok }' ||
				die "$tag: $name did not arrive whole; the release is unchanged"
		done
	fi

	# b. the tag to the built commit
	if ! write gh api -X PATCH "repos/$GH_REPO/git/refs/tags/$tag" -f sha="$SHA" -F force=true --silent; then
		echo "::warning::$tag: GitHub refused to move the tag to $SHORT; the tag keeps its old commit"
	fi

	# c. swap: old file renamed away, new file renamed to its name
	have=$(assets "$tag")
	# leftovers of an aborted run would block the rename below
	for id in $(echo "$have" | awk -F'\t' '$4 ~ /^old-/ { print $1 }'); do
		write retry gh api -X DELETE "repos/$GH_REPO/releases/assets/$id" --silent
	done
	for f in "$dir"/*; do
		name=$(basename "$f")
		id=$(asset_id "$name" "$have")
		[ -z "$id" ] || write retry gh api -X PATCH "repos/$GH_REPO/releases/assets/$id" -f name="old-$RUN.$name" --silent
		id=$(asset_id "upload-$RUN.$name" "$have")
		if [ -n "$id" ]; then
			write retry gh api -X PATCH "repos/$GH_REPO/releases/assets/$id" -f name="$name" --silent
		elif [ -n "$DRY_RUN" ]; then
			echo "    DRY_RUN: rename upload-$RUN.$name to $name"
		else
			die "$tag: the uploaded upload-$RUN.$name is gone"
		fi
	done

	# d. the old files, files the new build does not have, leftovers
	have=$(assets "$tag")
	echo "$have" | while IFS=$'\t' read -r id _ _ name; do
		[ -n "$name" ] || continue
		case $name in
		old-* | upload-*) ;;
		*)
			[ ! -e "$dir/$name" ] || continue
			if [ -f "$STAGE/$tag.keep-old" ]; then
				echo "    keep old $name"
				continue
			fi
			;;
		esac
		echo "    delete $name"
		write retry gh api -X DELETE "repos/$GH_REPO/releases/assets/$id" --silent
	done

	# e. title, description
	write retry gh release edit "$tag" --title "$title" --notes-file "$notes"
	[ -z "$DRY_RUN" ] || sed 's/^/    | /' "$notes"
}

while read -r tag; do
	[ -n "$tag" ] || continue
	[ -d "$STAGE/$tag" ] || die "$tag is in $STAGE/order but not staged"
	publish_tag "$tag"
done < "$STAGE/order"
echo ">>> published: $(tr '\n' ' ' < "$STAGE/order")"
