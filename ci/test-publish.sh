#!/usr/bin/env bash
# Self-contained release gate tests; all GitHub responses and refs are local.
set -euo pipefail
source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
mkdir "$root/bin"
cat > "$root/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case "$1 $2" in
  "api repos/fake/Zigtask/commits/main")
    if [[ "$MOCK_MODE" == superseded || ( "$MOCK_MODE" == raced && -f "$MOCK_STATE/draft" ) ]]; then
      printf '%040d\n' 0
    else printf '%s\n' "$GITHUB_SHA"; fi ;;
  "api repos/fake/Zigtask/commits/refs/tags/v0.2.0")
    git rev-list -n 1 v0.2.0 ;;
  "release create")
    [[ "$3" == v0.2.0 && "$*" == *"--draft"* && "$*" == *"--target $GITHUB_SHA"* ]]
    [[ ! -e "$MOCK_STATE/draft" && ! -e "$MOCK_STATE/published" ]]
    touch "$MOCK_STATE/draft" ;;
  "release view")
    case "$*" in
      *"isDraft,targetCommitish,assets"*)
        [[ -f "$MOCK_STATE/draft" ]]
        printf '{"isDraft":true,"targetCommitish":"%s","assets":[{"name":"Zigtask-v0.2.0-windows-x64.zip"},{"name":"SHA256SUMS.txt"}]}\n' "$GITHUB_SHA" ;;
      *"isDraft"*) [[ -f "$MOCK_STATE/published" ]]; printf 'false\n' ;;
      *"url"*) [[ -f "$MOCK_STATE/published" ]]; printf 'https://example.invalid/releases/v0.2.0\n' ;;
      *) exit 70 ;;
    esac ;;
  "release edit")
    [[ "$3" == v0.2.0 && "$*" == *"--draft=false"* && -f "$MOCK_STATE/draft" ]]
    git tag v0.2.0 "$GITHUB_SHA"
    git push --quiet origin refs/tags/v0.2.0
    mv "$MOCK_STATE/draft" "$MOCK_STATE/published" ;;
  *) printf 'Unexpected fake gh call: %s\n' "$*" >&2; exit 70 ;;
esac
MOCK
chmod +x "$root/bin/gh"
export PATH="$root/bin:$PATH"

scenario() (
    set -e
    export MOCK_MODE="$1"
    dir="$root/$1"
    mkdir "$dir"
    git init --quiet --bare "$dir/origin.git"
    git init --quiet "$dir/work"
    cd "$dir/work"
    git config user.name Test
    git config user.email test@example.invalid
    git remote add origin "$dir/origin.git"
    mkdir -p ci docs/releases dist "$dir/state"
    cp "$source_dir/ci/publish.sh" ci/
    printf '0.2.0\n' > VERSION
    printf 'Fake release notes\n' > docs/releases/v0.2.0.md
    git add ci VERSION docs
    git commit --quiet -m fixture
    export GITHUB_SHA="$(git rev-parse HEAD)"
    export GITHUB_REPOSITORY=fake/Zigtask
    export MOCK_STATE="$dir/state"
    git push --quiet origin HEAD:refs/heads/main
    (
        cd dist
        printf 'Fake ZIP fixture\n' > Zigtask-v0.2.0-windows-x64.zip
        sha256sum Zigtask-v0.2.0-windows-x64.zip > SHA256SUMS.txt
    )
    if [[ "$1" == corrupt ]]; then printf 'changed\n' >> dist/Zigtask-v0.2.0-windows-x64.zip; fi
    if [[ "$1" == existing || "$1" == orphan ]]; then
        git tag v0.2.0 "$GITHUB_SHA"
        git push --quiet origin refs/tags/v0.2.0
        if [[ "$1" == existing ]]; then touch "$MOCK_STATE/published"; fi
    fi

    rc=0
    bash ci/publish.sh > "$dir/output" 2>&1 || rc=$?
    case "$1" in
        fresh) [[ "$rc" == 0 && -f "$MOCK_STATE/published" &&
                  "$(git rev-list -n 1 v0.2.0)" == "$GITHUB_SHA" ]] ;;
        existing) [[ "$rc" == 0 && -f "$MOCK_STATE/published" && ! -f "$MOCK_STATE/draft" ]] ;;
        superseded) [[ "$rc" == 0 && ! -f "$MOCK_STATE/published" && ! -f "$MOCK_STATE/draft" ]] ;;
        corrupt|orphan) [[ "$rc" != 0 && ! -f "$MOCK_STATE/published" && ! -f "$MOCK_STATE/draft" ]] ;;
        raced) [[ "$rc" != 0 && ! -f "$MOCK_STATE/published" && -f "$MOCK_STATE/draft" ]] ;;
    esac
)
failed=0
for case_name in fresh existing superseded corrupt orphan raced; do
    if (scenario "$case_name"); then
        printf 'PASS release gate: %s\n' "$case_name"
    else
        printf 'FAIL release gate: %s\n' "$case_name" >&2
        cat "$root/$case_name/output" >&2 || true
        failed=1
    fi
done
exit "$failed"
