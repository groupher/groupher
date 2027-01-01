"""仅复用平台与官方基础层一致的 PR 内制品。任一缓存异常均退回 Dockerfile。"""
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

DOCKERFILE = Path("ops/postgres/Dockerfile")
BASE = "postgres:15.20-bookworm"
ARCHIVE_TAG = "groupher-ci-postgres-cache:15.20"
ROOT = Path(os.environ["RUNNER_TEMP"])
CACHE = ROOT / "groupher-postgres"
IDENTITY = ROOT / "groupher-postgres-inputs.json"
ARCHIVE = CACHE / "image.tar"
RECORD = CACHE / "record.json"


def digest(path):
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def docker_json(*args):
    return json.loads(subprocess.check_output(["docker", *args]))


def identity():
    source = DOCKERFILE.read_text()
    require(re.findall(r"^FROM (\S+)", source, re.M) == [BASE, BASE], "unexpected base")
    index = docker_json("buildx", "imagetools", "inspect", "--raw", BASE)
    platform, = [
        item for item in index["manifests"]
        if item["platform"]["os"] == "linux" and item["platform"]["architecture"] == "amd64"
    ]
    manifest = platform["digest"]
    require(re.fullmatch(r"sha256:[0-9a-f]{64}", manifest), "invalid digest")
    image = docker_json("buildx", "imagetools", "inspect", f"{BASE}@{manifest}", "--format", "{{json .Image}}")
    require((image["os"], image["architecture"]) == ("linux", "amd64"), "wrong platform")
    layers = image["rootfs"]["diff_ids"]
    require(layers and all(re.fullmatch(r"sha256:[0-9a-f]{64}", layer) for layer in layers), "invalid layers")
    inputs = {"source": digest(DOCKERFILE), "manifest": manifest, "layers": layers}
    IDENTITY.write_text(json.dumps(inputs))
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print("key=linux-amd64-" + digest(IDENTITY), file=output)


def inspect(tag):
    inputs = json.loads(IDENTITY.read_text())
    require(inputs["source"] == digest(DOCKERFILE), "Dockerfile changed")
    image = docker_json("image", "inspect", "--format", "{{json .}}", tag)
    require((image["Os"], image["Architecture"]) == ("linux", "amd64"), "wrong architecture")
    layers = image["RootFS"]["Layers"]
    expected = inputs["layers"]
    require(layers[:len(expected)] == expected and len(layers) > len(expected), "wrong base or missing extension")
    require(any(re.fullmatch(r"PG_VERSION=15[.]20(?:[-.].*)?", env) for env in image["Config"]["Env"]), "wrong PostgreSQL version")
    return image["Id"]


def restore(tag):
    require(not any(path.is_symlink() for path in (CACHE, ARCHIVE, RECORD)), "unexpected link")
    record = json.loads(RECORD.read_text())
    require(record["identity"] == digest(IDENTITY), "stale identity")
    require(record["archive"] == digest(ARCHIVE), "archive checksum mismatch")
    subprocess.run(["docker", "image", "load", "-i", ARCHIVE], check=True, timeout=30)
    require(inspect(ARCHIVE_TAG) == record["image"], "image ID mismatch")
    subprocess.run(["docker", "image", "tag", ARCHIVE_TAG, tag], check=True)


def save(tag):
    image = inspect(tag)
    CACHE.mkdir(exist_ok=False)
    subprocess.run(["docker", "image", "tag", tag, ARCHIVE_TAG], check=True)
    subprocess.run(["docker", "image", "save", "-o", ARCHIVE, ARCHIVE_TAG], check=True, timeout=30)
    RECORD.write_text(json.dumps({"identity": digest(IDENTITY), "archive": digest(ARCHIVE), "image": image}))
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print("postgres-cache-ready=true", file=output)


def build(tag):
    start = time.monotonic()
    hit = os.environ.get("PG_CACHE_HIT") == "true"
    if hit:
        try:
            restore(tag)
            print(f"PostgreSQL image: verified hit in {time.monotonic() - start:.1f}s", flush=True)
            return
        except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as error:
            print(f"PostgreSQL image: cold fallback ({error})", flush=True)
            # 提前启动只负责恢复。失效时由常规准备执行完整构建，避免受提前启动超时限制。
            if os.environ.get("PG_CACHE_RESTORE_ONLY") == "true":
                raise SystemExit(75) from error
    subprocess.run(["docker", "build", "-t", tag, "-f", DOCKERFILE, "ops/postgres"], check=True)
    print(f"PostgreSQL image: cold in {time.monotonic() - start:.1f}s", flush=True)
    if not hit and os.environ.get("PG_CACHE_WRITE") == "true":
        try:
            save(tag)
            print(f"PostgreSQL image: staged {ARCHIVE.stat().st_size} bytes in {time.monotonic() - start:.1f}s", flush=True)
        except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as error:
            print(f"PostgreSQL image: publication disabled ({error})", flush=True)


if __name__ == "__main__":
    if sys.argv[1] == "identity":
        identity()
    else:
        build(sys.argv[2])
