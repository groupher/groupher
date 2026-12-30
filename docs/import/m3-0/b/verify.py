"""复核冻结清单。默认离线，只在 --source 时读取固定提交的公开元数据与抽检文件。"""
import argparse
import hashlib
import json
import posixpath
import re
from copy import deepcopy
from functools import lru_cache
import subprocess
from pathlib import Path


@lru_cache(maxsize=None)
def fetch(url):
    return subprocess.check_output(["curl", "-fsSL", "--max-time", "90", "--retry", "1", url])


def tree(entry):
    base = "https://api.github.com/repos/" + entry["repository"] + "/git/trees/"
    sha = entry["commit"]
    root = entry["root"]
    if root != ".":
        for part in root.split("/"):
            items = json.loads(fetch(base + sha))["tree"]
            sha = next(item["sha"] for item in items if item["path"] == part)
    result = json.loads(fetch(base + sha + "?recursive=1"))
    assert not result["truncated"]
    return {
        item["path"] for item in result["tree"]
        if item["type"] == "blob" and item["path"].endswith((".md", ".mdx"))
        and (entry["scope"] == ["."] or item["path"].split("/")[0] in entry["scope"])
    }


def destination(entry, link):
    path = link["reference"].split("#", 1)[0]
    if path.startswith("https://"):
        return "外部图片"
    if path.startswith("/"):
        path = path.lstrip("/")
        if entry["framework"] == "Rspress":
            path = "en/" + path
        if entry["framework"] == "Fumadocs":
            path = path.removeprefix("docs/")
    else:
        path = posixpath.join(posixpath.dirname(link["source"]), path)
    path = posixpath.normpath(path)
    if path in entry.get("documentIds", {}):
        return entry["documentIds"][path]
    candidates = [path, path + ".md", path + ".mdx", path + "/index.mdx"]
    matches = [p for p in candidates if p in entry["navigation"]]
    if not matches and any(p in entry.get("missing", []) for p in candidates):
        return "缺失目标"
    assert len(matches) == 1, (path, matches)
    return matches[0]


def verify_references(entry, read):
    for link in entry["links"]:
        ref = link["reference"]
        body = read(link["source"])
        assert re.search(r'\]\(' + re.escape(ref) + r'\)|^\[[^\]]+\]:\s*' +
                         re.escape(ref) + r'$|href="' + re.escape(ref) + r'"', body, re.M), ref
        target = destination(entry, link)
        assert target == link["target"], (ref, target)
        if "#" in ref:
            anchor = ref.split("#", 1)[1]
            headings = re.findall(r"^#{1,6}\s+(.+)$", read(target), re.M)
            assert any(re.sub(r"[^\w-]", "", title.lower().replace(" ", "-")) == anchor
                       for title in headings), (target, anchor)
    for asset in entry["assets"]:
        ref = asset["reference"]
        assert re.search(r'!\[[^\]]*\]\(' + re.escape(ref) + r'\)', read(asset["source"])), ref
        if ref.startswith("https://"):
            assert asset["file"] is None
        elif ref.startswith("/"):
            assert asset["file"] == "public" + ref
        else:
            expected = posixpath.normpath(posixpath.join(entry["root"],
                                         posixpath.dirname(asset["source"]), ref))
            assert expected == asset["file"]


def source_reader(entry):
    prefix = "https://raw.githubusercontent.com/{repository}/{commit}/".format(**entry)
    root = "" if entry["root"] == "." else entry["root"] + "/"

    def read(path):
        return fetch(prefix + root + path).decode()

    return read


def check(entry, source):
    pages = entry["navigation"]
    excluded = entry["excluded"]
    paths = set(pages) | set(excluded)
    assert len(paths) == entry["files"] <= 300
    assert len(pages) == len(set(pages)) == entry["expectedPages"]
    assert not set(pages).intersection(excluded)
    assert all(excluded.values())
    assert set(entry.get("documentIds", {}).values()).issubset(pages)
    assert not paths.intersection(entry.get("missing", []))
    positions = sorted({0, len(pages) // 2, len(pages) - 1})
    assert [sample["path"] for sample in entry["samples"]] == [pages[i] for i in positions]
    assert all(link["source"] in pages for link in entry["links"])
    for link in entry["links"]:
        assert destination(entry, link) == link["target"]
    if not source:
        return

    assert tree(entry) == paths
    prefix = "https://raw.githubusercontent.com/{repository}/{commit}/".format(**entry)
    read = source_reader(entry)
    verify_references(entry, read)
    for key, path in entry.get("documentIds", {}).items():
        assert re.search(r"^id:\s*" + re.escape(key) + r"$", read(path), re.M)
    for sample in entry["samples"]:
        body = read(sample["path"])
        assert sample["title"] in body and sample["marker"] in body
    for asset in entry["assets"]:
        if asset["sha256"]:
            assert hashlib.sha256(fetch(prefix + asset["file"])).hexdigest() == asset["sha256"]


def controls(entries):
    for framework, field, key, invalid in [
        ("MkDocs", "assets", "reference", "img/not-present.png"),
        ("VitePress", "links", "target", "guide/index.md"),
    ]:
        entry = deepcopy(next(item for item in entries if item["framework"] == framework))
        read = source_reader(entry)
        verify_references(entry, read)
        entry[field][0][key] = invalid
        try:
            verify_references(entry, read)
        except AssertionError as error:
            print(framework, "负控拒绝", error)
        else:
            raise AssertionError("负控漏检 " + framework)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", action="store_true")
    parser.add_argument("--controls", action="store_true")
    parser.add_argument("--references", action="store_true")
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--supplement", action="store_true")
    selection.add_argument("--large", action="store_true")
    args = parser.parse_args()
    entries = json.loads(Path(__file__).with_name("expectations.json").read_text())
    if args.supplement:
        entries = [json.loads(Path(__file__).with_name("fumadocs.json").read_text())]
    if args.large:
        entries = [json.loads(Path(__file__).with_name("large.json").read_text())]
    if args.references:
        for entry in entries:
            verify_references(entry, source_reader(entry))
            print(entry["framework"], "引用通过")
        raise SystemExit
    if args.controls:
        controls(entries)
        raise SystemExit
    if not args.supplement and not args.large:
        assert len({entry["framework"] for entry in entries}) == len(entries) == 7
    for entry in entries:
        check(entry, args.source)
        print(entry["framework"], entry["files"], entry["expectedPages"], len(entry["excluded"]))
    if args.supplement or args.large:
        raise SystemExit
    print("合计", *(sum(entry[key] for entry in entries) for key in ("files", "expectedPages")),
          sum(len(entry["excluded"]) for entry in entries))
