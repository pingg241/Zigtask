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
    [[ -f "$4" && "$4" == */Zigtask-v0.2.0-windows-x64.zip && -f "$5" && "$5" == */Zigtask-v0.2.0-windows-arm64.zip ]]
    [[ -f "$6" && "$6" == */SHA256SUMS.txt && "$(wc -l < "$6")" -eq 2 ]]
    [[ ! -e "$MOCK_STATE/draft" && ! -e "$MOCK_STATE/published" ]]
    touch "$MOCK_STATE/draft" ;;
  "release view")
    case "$*" in
      *"isDraft,targetCommitish,assets"*)
        [[ -f "$MOCK_STATE/draft" ]]
        printf '{"isDraft":true,"targetCommitish":"%s","assets":[{"name":"Zigtask-v0.2.0-windows-x64.zip"},{"name":"Zigtask-v0.2.0-windows-arm64.zip"},{"name":"SHA256SUMS.txt"}]}\n' "$GITHUB_SHA" ;;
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
    cp "$source_dir/ci/"{publish.sh,assemble-release.py} ci/
    printf '0.2.0\n' > VERSION
    printf 'Fake release notes\n' > docs/releases/v0.2.0.md
    git add ci VERSION docs
    git commit --quiet -m fixture
    export GITHUB_SHA="$(git rev-parse HEAD)"
    export GITHUB_REPOSITORY=fake/Zigtask
    export MOCK_STATE="$dir/state"
    git push --quiet origin HEAD:refs/heads/main
    python3 - "$1" <<'PYMOCK'
import hashlib
from pathlib import Path
import struct
import sys
import zipfile

for arch, pe in (("x64", 0x8664), ("arm64", 0xAA64)):
    if sys.argv[1] == "missing-arm" and arch == "arm64":
        continue
    folder = Path("dist") / arch
    folder.mkdir()
    exe = bytearray(128)
    exe[:2] = b"MZ"
    struct.pack_into("<I", exe, 0x3C, 64)
    exe[64:68] = b"PE\0\0"
    struct.pack_into("<H", exe, 68, 0x8664 if sys.argv[1] == "swapped" else pe)
    name = f"Zigtask-v0.2.0-windows-{arch}.zip"
    archive = folder / name
    with zipfile.ZipFile(archive, "w") as z:
        z.writestr("Zigtask.exe", exe)
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    text = f"{digest}  {name}\n"
    if sys.argv[1] == "extra-manifest" and arch == "arm64":
        text += f"{digest}  {name}\n"
    (folder / "SHA256SUMS.txt").write_text(text, encoding="ascii")
PYMOCK
    if [[ "$1" == corrupt ]]; then printf 'changed\n' >> dist/x64/Zigtask-v0.2.0-windows-x64.zip; fi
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
        corrupt|missing-arm|swapped|extra-manifest|orphan)
            [[ "$rc" != 0 && ! -f "$MOCK_STATE/published" && ! -f "$MOCK_STATE/draft" ]] || exit 1
            case "$1" in
                corrupt|extra-manifest) grep -q 'checksum file must identify' "$dir/output" ;;
                missing-arm) grep -q 'No such file or directory.*arm64' "$dir/output" ;;
                swapped) grep -q 'package architecture does not match' "$dir/output" ;;
                orphan) grep -q 'already exists without a published release' "$dir/output" ;;
            esac ;;

        raced) [[ "$rc" != 0 && ! -f "$MOCK_STATE/published" && -f "$MOCK_STATE/draft" ]] ;;
    esac
)
failed=0
for case_name in fresh existing superseded corrupt missing-arm swapped extra-manifest orphan raced; do
    if (scenario "$case_name"); then
        printf 'PASS release gate: %s\n' "$case_name"
    else
        printf 'FAIL release gate: %s\n' "$case_name" >&2
        cat "$root/$case_name/output" >&2 || true
        failed=1
    fi
done
exit "$failed"
