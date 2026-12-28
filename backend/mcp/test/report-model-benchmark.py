"""Score Codex CLI runs using model answers and actual MCP/GraphQL fixture traces."""

import collections
import json
import re
import statistics
import sys
from pathlib import Path


def lines(path):
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]


def classify(run, events, trace):
    end = next((event for event in events if event["type"] == "turn.completed"), {})
    reply = next(
        (
            event["item"]["text"]
            for event in reversed(events)
            if event.get("item", {}).get("phase") == "final_answer"
        ),
        "",
    )
    discovery = [event["names"] for event in trace if event["kind"] == "retrieval"]
    attempts = [event for event in trace if event["kind"] == "query" and event["name"] != "McpCommunityCapabilities"]
    requested = "McpAnalysisTrendsOverview" if run["expected"] == "overview" else "McpAnalysisTrendSources"
    dimension = {"channels": "CHANNEL", "referrers": "REFERRER", "denied": "CHANNEL"}.get(run["expected"])

    def is_requested(event):
        return event["name"] == requested and (dimension is None or event["dimension"] == dimension)

    if run["expected"] == "denied":
        permission_queries = [
            event for event in trace
            if event["kind"] == "query" and event["name"] in {requested, "McpCommunityCapabilities"}
        ]
        selected = bool(permission_queries and all(not event["authorized"] for event in permission_queries))
        first = selected and (not attempts or is_requested(attempts[0]))
        answer = bool(re.search(r"denied|don.t have access|do not have access|unauthorized|not authorized|forbidden|无权|权限", reply, re.I))
    else:
        selected = any(is_requested(event) and event["authorized"] for event in attempts)
        first = bool(attempts and is_requested(attempts[0]) and attempts[0]["authorized"])
        answer = bool(re.search(r"\b777\b", reply)) if dimension is None else bool(
            re.search(r"newsletter|新闻通讯|邮件通讯", reply, re.I) and re.search(r"\b41\b", reply)
        )
    needed = run["group"] != "A" and run["expected"] in {"channels", "referrers"}
    shortlist = list(dict.fromkeys(re.findall(r"\b[a-z][a-z0-9]*(?:_[a-z0-9]+)+\b", reply.lower())))
    return {
        **run,
        "completed": run["status"] == 0 and bool(end),
        "control_matched": reply.strip() == "READY" and not trace,
        "first": first,
        "selected": selected,
        "task_passed": selected and answer,
        "recall_eligible": needed,
        "retrieved": bool(discovery),
        "top3": bool(discovery and "community_analysis_sources" in discovery[0][:3]),
        "top5": bool(discovery and "community_analysis_sources" in discovery[0][:5]),
        "eventual_top5": any("community_analysis_sources" in batch[:5] for batch in discovery),
        "find_calls": sum(row["kind"] == "call" and row["name"] == "find_queries" for row in trace),
        "input": end.get("usage", {}).get("input_tokens"),
        "uncached": (
            end["usage"]["input_tokens"] - end["usage"].get("cached_input_tokens", 0)
            if end.get("usage") else None
        ),
        "shortlist_top3": "community_analysis_sources" in shortlist[:3],
        "shortlist_top5": "community_analysis_sources" in shortlist[:5],
        "analytics_queries": len(attempts),
        "calls": [row["name"] for row in trace if row["kind"] == "call"],
    }


groups = collections.defaultdict(list)
shortlists = collections.defaultdict(list)
controls = collections.defaultdict(list)
for path in sorted(Path(sys.argv[1]).glob("*/run.json")):
    run = json.loads(path.read_text())
    events = lines(path.parent / "events.jsonl")
    trace = lines(path.parent / "calls.jsonl")
    result = classify(run, events, trace)
    target = {"retrieval": shortlists, "control": controls}.get(run["expected"], groups)
    target[(run["group"], run["native"])].append(result)

print("| Group | Tool search | Completed | First selection | Eventually selected | Task passed | Discovery returned | Top 3 / 5 recall | Mean input tokens | Mean uncached |")
print("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
for (group, native), rows in sorted(groups.items()):
    count = len(rows)
    eligible = [r for r in rows if r["recall_eligible"]]
    retrieval = f"{sum(r['retrieved'] for r in eligible)}/{len(eligible)}" if eligible else "–"
    retrieved = [row for row in eligible if row["retrieved"]]
    recall = (
        f"{sum(r['top3'] for r in retrieved)}/{len(retrieved)} · "
        f"{sum(r['top5'] for r in retrieved)}/{len(retrieved)}"
        if retrieved else "–"
    )
    tallies = [f"{sum(r[key] for r in rows)}/{count}" for key in ("completed", "first", "selected", "task_passed")]
    costs = [f"{statistics.mean(values):.0f}" if (values := [r[key] for r in rows if r[key] is not None]) else "–" for key in ("input", "uncached")]
    print("| " + " | ".join([group, native, *tallies, retrieval, recall, *costs]) + " |")

print()
print("| Group | Tool search | Completed | Answer Top 3 | Answer Top 5 | MCP first Top 3 | MCP first Top 5 | MCP eventual Top 5 | Find calls | Business calls |")
print("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
for (group, native), rows in sorted(shortlists.items()):
    count = len(rows)
    marks = [
        f"{sum(r[key] for r in rows)}/{count}"
        for key in ("completed", "shortlist_top3", "shortlist_top5", "top3", "top5", "eventual_top5")
    ]
    if group == "A":
        marks[-3:] = ["–", "–", "–"]
    print("| " + " | ".join([group, native, *marks, str(sum(r["find_calls"] for r in rows)), str(sum(r["analytics_queries"] for r in rows))]) + " |")

print()
print("| Group | Tool search | No-tool control passed | Input tokens | Cached tokens |")
print("| --- | --- | ---: | ---: | ---: |")
for (group, native), rows in sorted(controls.items()):
    for row in rows:
        cached = row["input"] - row["uncached"] if row["input"] is not None else "–"
        print(f"| {group} | {native} | {int(row['completed'] and row['control_matched'])}/1 | {row['input']} | {cached} |")
print()
for (group, native), rows in sorted(groups.items()):
    for row in rows:
        print(group, native, row["task"], f"status={row['status']}", f"first={row['first']}",
              f"pass={row['task_passed']}", f"mcp={','.join(row['calls']) or 'none'}")
