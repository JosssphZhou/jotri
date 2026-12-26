#!/usr/bin/env python3
"""在 macOS 下载并校验早页的本地语音依赖。"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def tree_sha256(root):
    """Hash the unpacked framework without following links or relying on timestamps."""
    digest = hashlib.sha256()
    for item in sorted(root.rglob("*")):
        if item.is_symlink():
            kind, value = "link", os.readlink(item)
        elif item.is_dir():
            kind, value = "dir", ""
        elif item.is_file():
            kind = "exec" if item.stat().st_mode & 0o111 else "file"
            value = sha256(item)
        else:
            raise ValueError(f"框架中有不支持的文件类型 {item.name}")
        record = [item.relative_to(root).as_posix(), kind, value]
        digest.update(json.dumps(record, separators=(",", ":")).encode() + b"\n")
    return digest.hexdigest()


def verify_file(path, spec, prefix):
    if path.is_symlink() or not path.is_file():
        raise ValueError("需要普通文件")
    if path.stat().st_size != spec[prefix + "_byte_length"]:
        raise ValueError("文件大小与清单不符")
    if sha256(path) != spec[prefix + "_sha256"]:
        raise ValueError("文件 SHA-256 与清单不符")


def verify(path, spec):
    if "archive_url" in spec:
        if path.is_symlink() or not path.is_dir():
            raise ValueError("需要完整的框架目录")
        if tree_sha256(path) != spec["tree_sha256"]:
            raise ValueError("框架目录 SHA-256 与清单不符")
    else:
        verify_file(path, spec, "artifact")


def download(url, path):
    subprocess.run([
        "/usr/bin/curl", "--disable", "--fail", "--silent", "--show-error",
        "--location", "--proto", "=https", "--proto-redir", "=https",
        "--retry", "3", "--connect-timeout", "30", "--output", path, "--", url,
    ], check=True)


def install(target, spec):
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".fetch-", dir=target.parent) as temp:
        if "archive_url" in spec:
            archive = Path(temp) / "framework.zip"
            download(spec["archive_url"], archive)
            verify_file(archive, spec, "archive")
            # ditto preserves the framework's executable bits and relative symlinks.
            subprocess.run(["/usr/bin/ditto", "-x", "-k", archive, temp], check=True)
            staged = Path(temp) / spec["archive_member"]
            staged.resolve().relative_to(Path(temp).resolve())
        else:
            staged = Path(temp) / target.name
            download(spec["artifact_url"], staged)
        verify(staged, spec)
        if os.path.lexists(target):
            raise FileExistsError("目标在下载期间出现，已保留原件")
        staged.rename(target)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="只读校验，不联网，不写文件")
    args = parser.parse_args()
    manifest = json.loads((ROOT / "Vendor/provenance.json").read_text(encoding="utf-8"))
    failed = False
    for key in ("whisper.cpp", "Whisper", "Silero"):
        spec = manifest[key]
        folder = "Vendor" if "archive_url" in spec else "Resources"
        filename = spec["artifact"]
        if not filename or Path(filename).name != filename or filename == "..":
            raise ValueError(f"文件名无效 {filename}")
        target = ROOT / folder / filename
        name = target.relative_to(ROOT)
        try:
            if target.parent.is_symlink():
                raise ValueError("目标目录不能是符号链接")
            if os.path.lexists(target):
                verify(target, spec)
            elif args.check:
                raise FileNotFoundError("文件缺失")
            else:
                print(f"正在下载 {name}", flush=True)
                install(target, spec)
            print(f"校验通过 {name}", flush=True)
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            print(f"校验失败 {name}，{error}", file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, KeyError, ValueError, TypeError) as error:
        sys.exit(f"请检查 Vendor/provenance.json，{error}")
