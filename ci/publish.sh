#!/usr/bin/env bash
set -euo pipefail

version=$(tr -d '\r\n' < VERSION)
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
tag="v$version"
notes="docs/releases/$tag.md"
x64="Zigtask-$tag-windows-x64.zip"
arm64="Zigtask-$tag-windows-arm64.zip"
repo="$GITHUB_REPOSITORY"
[[ -s "$notes" ]]
[[ "$(git rev-parse HEAD)" == "$GITHUB_SHA" ]]
assets=$(mktemp -d)
trap 'rm -rf -- "$assets"' EXIT
python3 ci/assemble-release.py "$tag" dist "$assets"

main=$(gh api "repos/$repo/commits/main" --jq .sha)
if [[ "$main" != "$GITHUB_SHA" ]]; then
    echo "Skipping superseded main commit $GITHUB_SHA."
    exit 0
fi

tags=$(git ls-remote --tags origin "refs/tags/$tag")
if [[ -n "$tags" ]]; then
    if gh release view "$tag" --repo "$repo" --json isDraft --jq .isDraft | grep -qx false; then
        echo "$tag is already published; no assets or tags will be changed."
        exit 0
    fi
    echo "Tag $tag already exists without a published release. Check it before retrying." >&2
    exit 1
fi

gh release create "$tag" "$assets/$x64" "$assets/$arm64" "$assets/SHA256SUMS.txt" --repo "$repo" \
    --target "$GITHUB_SHA" --title "Zigtask $tag" --notes-file "$notes" --draft
draft=$(gh release view "$tag" --repo "$repo" --json isDraft,targetCommitish,assets)
jq -e --arg sha "$GITHUB_SHA" --arg x64 "$x64" --arg arm64 "$arm64" \
    '.isDraft and .targetCommitish == $sha and ([.assets[].name] | sort) == ([$x64,$arm64,"SHA256SUMS.txt"] | sort)' <<< "$draft"
main=$(gh api "repos/$repo/commits/main" --jq .sha)
[[ "$main" == "$GITHUB_SHA" ]]
if [[ -n "$(git ls-remote --tags origin "refs/tags/$tag")" ]]; then
    [[ "$(gh api "repos/$repo/commits/refs/tags/$tag" --jq .sha)" == "$GITHUB_SHA" ]]
fi
gh release edit "$tag" --repo "$repo" --draft=false
actual=$(gh api "repos/$repo/commits/refs/tags/$tag" --jq .sha)
[[ "$actual" == "$GITHUB_SHA" ]]
gh release view "$tag" --repo "$repo" --json url --jq .url
