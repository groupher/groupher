"""Summarize hosted SDK captures and simulate larger directories with declared fixtures."""

import json
import math
import re
import statistics
import sys
from pathlib import Path

import tiktoken

ENCODING = tiktoken.get_encoding("o200k_base")
ROOT = Path(__file__).resolve().parents[3]


def tokens(payload):
    return len(ENCODING.encode(json.dumps(payload, ensure_ascii=False, separators=(",", ":"))))


def percentile(values, fraction):
    return sorted(values)[math.ceil(len(values) * fraction) - 1]


def hosted(captures):
    print("| Group | Task | Session | Passed | Mean tool tokens | Auth / task | Phoenix / task | Discovery / task | P50 ms | P95 ms |")
    print("| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for group, data in captures.items():
        for task in ("overview", "sources", "unauthorized"):
            for session in ("cold", "repeat"):
                rows = [row for row in data["samples"] if row["scenario"] == task and row["session"] == session]
                assert len(rows) == 5
                elapsed = [row["elapsedMs"] for row in rows]
                cost = statistics.mean(sum(tokens(payload) for payload in row["payloads"]) for row in rows)
                auth, phoenix, discovery = (
                    statistics.mean(row[field] for row in rows)
                    for field in ("authExchanges", "phoenixCalls", "discoveryCalls")
                )
                print(f"| {group} | {task} | {session} | 5/5 | {cost:.1f} | {auth:.1f} | {phoenix:.1f} | {discovery:.1f} | {statistics.median(elapsed):.1f} | {percentile(elapsed, .95):.1f} |")


def load_candidates():
    inventory = ROOT / "docs/mcp/roadmap/tool-inventory-baseline.md"
    rows = []
    for line in inventory.read_text().split("## 扩展候选逐项盘点", 1)[1].splitlines():
        match = re.match(r"^\| `([^\x60]+)`\s*\| (read|write)\s*\| ([RWDHM])\s*\|(.*)$", line)
        if match:
            name, effect, exposure, rest = match.groups()
            _, _, description = [part.strip() for part in rest.rstrip().rstrip("|").split("|", maxsplit=2)]
            rows.append((name, effect, exposure, description))
    assert len(rows) == 157
    return rows


def simulated_definition(candidate):
    name, effect, _, description = candidate
    properties = {
        "community": {"type": "string"},
        "resource": {"type": "string"},
        "limit": {"type": "integer", "minimum": 1, "maximum": 20},
    }
    required = ["community"]
    if effect == "write":
        properties["commandId"] = {"type": "string"}
        required.append("commandId")
    return {
        "name": name,
        "description": description,
        "inputSchema": {"type": "object", "properties": properties, "required": required},
        "annotations": {"readOnlyHint": effect == "read"},
    }


def simulated(captures):
    candidates = load_candidates()
    fixture = [
        ("list_articles", {"items": [{"ref": "post-1", "title": "导入失败反馈"}]}),
        ("list_comments", {"items": [{"article": "post-1", "summary": "导入后内容为空"}]}),
        ("list_tickets", {"items": [{"ref": "ticket-1", "title": "导入为空", "status": "OPEN"}]}),
    ]
    print("| Candidates | Group | Active tools incl. Feedback | Write tools | Cold list tokens | Cold workflow tokens | Repeat workflow tokens | Business calls | Discovery calls |")
    print("| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for size in (30, 60, 162):
        selected = [row for row in candidates[:size - 5] if row[2] not in {"H", "M"}]
        definitions = {row[0]: simulated_definition(row) for row in selected}
        classes = {row[0]: row[2] for row in selected}
        for group, data in captures.items():
            base = next(row for row in data["samples"] if row["session"] == "cold")["payloads"][0]
            additions = [definition for name, definition in definitions.items() if group == "A" or classes[name] != "D"]
            listing = {"tools": [*base["tools"], *additions]}
            flow = []
            discovery = 0
            for name, result in fixture:
                if group != "A" and classes[name] == "D":
                    definition = definitions[name]
                    item = {"name": name, "description": definition["description"]}
                    if group == "C":
                        flow.append({"items": [{**item, "requiredInputs": ["community"]}]})
                        discovery += 1
                    flow.append({"items": [definition]})
                    discovery += 1
                flow.append(result)
            warm = sum(map(tokens, flow))
            cold = tokens(listing)
            writes = list(classes.values()).count("W")
            print(f"| {size} | {group} | {len(listing['tools'])} | {writes} | {cold} | {cold + warm} | {warm} | {len(fixture)} | {discovery} |")


captures = {}
for path in sys.argv[1:]:
    with open(path, encoding="utf-8") as source:
        capture = json.load(source)
    captures[capture["benchmark"]] = capture
assert set(captures) == {"A", "B", "C"}
hosted(captures)
print()
simulated(captures)
