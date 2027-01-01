#!/usr/bin/env python3
"""只复用能与 Runner 本机官方 APT 索引中的 SHA256 对应的归档。"""
import hashlib
import pathlib
import re
import subprocess
import sys


def records(text):
    for block in text.strip().split("\n\n"):
        yield dict(line.split(": ", 1) for line in block.splitlines() if ": " in line and not line.startswith(" "))


def verified(path):
    metadata = subprocess.run(
        ["dpkg-deb", "--field", str(path), "Package", "Version", "Architecture"],
        check=True, capture_output=True, text=True,
    )
    fields = next(records(metadata.stdout))
    package = fields.get("Package", "")
    if not re.fullmatch(r"[a-z0-9][a-z0-9+.-]+", package):
        return False
    version, architecture = fields.get("Version", ""), fields.get("Architecture", "")
    # epoch 等特殊转义保守走冷装，不容许把另一合法包改名伪装为待安装包。
    if ":" in version or path.name != f"{package}_{version}_{architecture}.deb":
        return False
    index = subprocess.run(["apt-cache", "show", package], check=True, capture_output=True, text=True)
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    return any(
        record.get("Package") == package
        and record.get("Version") == fields.get("Version")
        and record.get("Architecture") == fields.get("Architecture")
        and record.get("SHA256") == digest
        for record in records(index.stdout)
    )


def main():
    root = pathlib.Path(sys.argv[1])
    kept = removed = 0
    for path in root.glob("*.deb"):
        if path.is_symlink() or not path.is_file():
            raise ValueError("归档必须是普通文件")
        try:
            valid = verified(path)
        except (OSError, ValueError, StopIteration, subprocess.SubprocessError):
            valid = False
        if valid:
            kept += 1
        else:
            # 本索引缺失或版本已过期时也冷装，不能仅凭归档名称或大小复用。
            path.unlink()
            removed += 1
    print(f"Full-stack APT restore verification: kept={kept} discarded={removed}")


if __name__ == "__main__":
    main()
