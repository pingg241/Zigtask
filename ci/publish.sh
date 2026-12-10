#!/usr/bin/env bash
set -euo pipefail

version=$(tr -d '\r\n' < VERSION)
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
tag="v$version"
notes="docs/releases/$tag.md"
zip="Zigtask-$tag-windows-x64.zip"
repo="$GITHUB_REPOSITORY"
[[ -s "$notes" ]]
[[ "$(git rev-parse HEAD)" == "$GITHUB_SHA" ]]
(
    cd dist
    expected=$(sha256sum "$zip")
    [[ "$expected" == "$(tr -d '\r' < SHA256SUMS.txt)" ]]
)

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

gh release create "$tag" "dist/$zip" dist/SHA256SUMS.txt --repo "$repo" \
    --target "$GITHUB_SHA" --title "Zigtask $tag" --notes-file "$notes" --draft
draft=$(gh release view "$tag" --repo "$repo" --json isDraft,targetCommitish,assets)
jq -e --arg sha "$GITHUB_SHA" --arg zip "$zip" \
    '.isDraft and .targetCommitish == $sha and ([.assets[].name] | sort) == ([$zip,"SHA256SUMS.txt"] | sort)' <<< "$draft"
main=$(gh api "repos/$repo/commits/main" --jq .sha)
[[ "$main" == "$GITHUB_SHA" ]]
if [[ -n "$(git ls-remote --tags origin "refs/tags/$tag")" ]]; then
    [[ "$(gh api "repos/$repo/commits/refs/tags/$tag" --jq .sha)" == "$GITHUB_SHA" ]]
fi
gh release edit "$tag" --repo "$repo" --draft=false
actual=$(gh api "repos/$repo/commits/refs/tags/$tag" --jq .sha)
[[ "$actual" == "$GITHUB_SHA" ]]
gh release view "$tag" --repo "$repo" --json url --jq .url
