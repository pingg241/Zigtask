"""Validate and assemble the two already-tested Windows packages (no network)."""
import argparse
import hashlib
import io
from pathlib import Path
import re
import struct
import zipfile

MACHINES = {"x64": 0x8664, "arm64": 0xAA64}
EXE_LIMIT = 512 * 1024


def verify(artifact_dir, name, machine):
    archive = artifact_dir / name
    manifest = artifact_dir / "SHA256SUMS.txt"
    if archive.is_symlink() or manifest.is_symlink() or archive.stat().st_size > 2 * EXE_LIMIT:
        raise ValueError(f"{name}: invalid artifact path or size")
    if manifest.stat().st_size > 256:
        raise ValueError(f"{name}: oversized checksum file")
    payload = archive.read_bytes()
    digest = hashlib.sha256(payload).hexdigest()
    checksum = f"{digest}  {name}"
    if manifest.read_text(encoding="ascii").splitlines() != [checksum]:
        raise ValueError(f"{name}: checksum file must identify exactly the tested archive")
    with zipfile.ZipFile(io.BytesIO(payload)) as z:
        entries = z.infolist()
        if len(entries) != 1 or entries[0].filename != "Zigtask.exe" or not 64 <= entries[0].file_size <= EXE_LIMIT:
            raise ValueError(f"{name}: expected one bounded portable executable")
        exe = z.read(entries[0])
    nt = struct.unpack_from("<I", exe, 0x3C)[0]
    if exe[:2] != b"MZ" or not 64 <= nt <= len(exe) - 6 or exe[nt:nt + 4] != b"PE\0\0":
        raise ValueError(f"{name}: not a supported Windows executable")
    if struct.unpack_from("<H", exe, nt + 4)[0] != machine:
        raise ValueError(f"{name}: package architecture does not match")
    return payload, checksum


def assemble(tag, artifacts, output):
    if not re.fullmatch(r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", tag):
        raise ValueError("invalid release tag")
    if output.exists() and (not output.is_dir() or any(output.iterdir())):
        raise ValueError("release assembly destination must be empty")
    verified = {}
    for architecture, machine in MACHINES.items():
        name = f"Zigtask-{tag}-windows-{architecture}.zip"
        verified[name] = verify(artifacts / architecture, name, machine)
    output.mkdir(parents=True, exist_ok=True)
    for name, (payload, _) in verified.items():
        (output / name).write_bytes(payload)
    checksums = "".join(checksum + "\n" for _, checksum in verified.values())
    (output / "SHA256SUMS.txt").write_text(checksums, encoding="ascii")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tag")
    parser.add_argument("artifacts", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    try:
        assemble(args.tag, args.artifacts, args.output)
    except (OSError, UnicodeError, ValueError, zipfile.BadZipFile, RuntimeError) as exc:
        parser.error(str(exc))
