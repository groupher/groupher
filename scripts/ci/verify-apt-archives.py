#!/usr/bin/env python3
"""只复用能与 Runner 本机官方 APT 索引中的 SHA256 对应的归档。"""
from collections import Counter
import hashlib
import pathlib
import re
import subprocess
import sys


def records(text):
    for block in text.strip().split("\n\n"):
        yield dict(line.split(": ", 1) for line in block.splitlines() if ": " in line and not line.startswith(" "))


def invalid_reason(path):
    metadata = subprocess.run(
        ["dpkg-deb", "--field", str(path), "Package", "Version", "Architecture"],
        check=True, capture_output=True, text=True,
    )
    fields = next(records(metadata.stdout))
    package = fields.get("Package", "")
    if not re.fullmatch(r"[a-z0-9][a-z0-9+.-]+", package):
        return "package"
    version, architecture = fields.get("Version", ""), fields.get("Architecture", "")
    if not re.fullmatch(r"(?:[0-9]+:)?[0-9][A-Za-z0-9.+~-]*", version):
        return "version"
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", architecture):
        return "architecture"
    # APT QuoteString 用小写 %3a 转义文件名中的冒号，索引仍须匹配原始版本。
    filename = f"{package}_{version.replace(':', '%3a')}_{architecture}.deb"
    if path.name != filename:
        return "filename"
    try:
        index = subprocess.run(["apt-cache", "show", package], check=True, capture_output=True, text=True)
    except subprocess.CalledProcessError:
        return "missing-index"
    matching = [
        record for record in records(index.stdout)
        if record.get("Package") == package
        and record.get("Version") == version
        and record.get("Architecture") == architecture
    ]
    if not matching:
        return "missing-entry"
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    if not any(record.get("SHA256") == digest for record in matching):
        return "hash"
    return None


def main():
    root = pathlib.Path(sys.argv[1])
    kept = 0
    discarded = Counter()
    for path in root.glob("*.deb"):
        if path.is_symlink() or not path.is_file():
            raise ValueError("归档必须是普通文件")
        try:
            reason = invalid_reason(path)
        except (OSError, ValueError, StopIteration, subprocess.SubprocessError):
            reason = "metadata"
        if reason is None:
            kept += 1
        else:
            # 本索引缺失或版本已过期时也冷装，不能仅凭归档名称或大小复用。
            path.unlink()
            discarded[reason] += 1
    print(f"Full-stack APT restore verification: kept={kept} discarded={sum(discarded.values())}")
    if discarded:
        print("Full-stack APT discard reasons:", " ".join(
            f"{reason}={count}" for reason, count in sorted(discarded.items())
        ))


if __name__ == "__main__":
    main()
