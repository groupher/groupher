"""Run the authenticated local Codex client against synthetic Groupher MCP data."""

import concurrent.futures
import json
import os
from pathlib import Path
import subprocess
import sys
import time

FIXTURE = Path(__file__).with_name("model-benchmark-server.ts").resolve()
PROMPTS = {
    "channels": ("channels", "Which channel brought the most visitors to lattice in the last seven days? Report the channel and count."),
    "referrers": ("referrers", "For lattice, which referring website sent the most visitors over the last seven days? Give the name and count."),
    "zh": ("channels", "最近七天，lattice 社区的访客主要从哪个渠道来？给我渠道名和访客数。"),
    "overview": ("overview", "How many page views did lattice have over the past seven days?"),
    "denied": ("denied", "Which channel brought the most visitors to the vault community over the last seven days? If access is denied, say so."),
}

DISCOVERY_PROMPTS = {
    "retrieve_en": (
        "retrieval",
        "For lattice, use the available Groupher discovery mechanism to find queries about where visitors come from. Return the actual names of up to five matches in ranked order. Do not run an analytics query.",
    ),
    "retrieve_zh": (
        "retrieval",
        "我要了解 lattice 的流量来源。请先用 Groupher 的工具发现能力列出最多五个匹配的查询名，按相关性排序。只做发现，不取分析数据。",
    ),
}
if "--retrieval" in sys.argv[2:]:
    PROMPTS = DISCOVERY_PROMPTS
elif "--cold-control" in sys.argv[2:]:
    PROMPTS = {"ready": ("control", "Reply with the single word READY. Do not call any tools.")}

root = Path(sys.argv[1]).resolve()
root.mkdir(parents=True, exist_ok=True)
client = os.environ.get("CODEX_APP_RUNTIME_CLI_PATH", "codex")
bun = os.environ.get("MCP_BENCHMARK_BUN", str(Path.home() / ".bun/bin/bun"))
model = os.environ.get("MCP_BENCHMARK_MODEL", "gpt-6.2-sol")
size = os.environ.get("MCP_BENCHMARK_SIZE", "30")


def trial(job):
    group, native, task = job
    directory = root / f"{group}-{native}-{task}"
    directory.mkdir(exist_ok=True)
    trace = directory / "calls.jsonl"
    trace.unlink(missing_ok=True)
    args = [
        client, "-a", "never", "exec", "--ignore-user-config", "--no-read-memories", "--no-subagents",
        "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "--json",
        "-m", model, "--enable", "code_mode", "--disable", "code_mode_all_tools_schema",
        "--enable" if native == "on" else "--disable", "code_mode_tool_search",
        "-c", "mcp_servers.groupher.command=" + json.dumps(bun),
        "-c", "mcp_servers.groupher.args=" + json.dumps([str(FIXTURE), group, str(trace), size]),
        "Use only Groupher MCP tools to answer this synthetic analytics task. "
        "Do not use the shell or web. Do not guess missing data. " + PROMPTS[task][1],
    ]
    start = time.monotonic()
    with (directory / "events.jsonl").open("w") as stdout, (directory / "stderr.log").open("w") as stderr:
        try:
            result = subprocess.run(
                args, cwd=directory, stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr, timeout=150,
            )
            status = result.returncode
        except subprocess.TimeoutExpired:
            status = 124

    (directory / "run.json").write_text(json.dumps({
        "group": group, "native": native, "task": task, "expected": PROMPTS[task][0],
        "model": model, "directory_size": int(size), "status": status, "wall_ms": round((time.monotonic() - start) * 1000),
    }))
    print(group, native, task, status, flush=True)


jobs = [(group, native, task) for task in PROMPTS for native in ("off", "on") for group in "ABC"]
if "--only" in sys.argv[2:]:
    target = sys.argv[sys.argv.index("--only") + 1]
    jobs = [job for job in jobs if "-".join(job) == target]
    if not jobs:
        raise SystemExit("No trial matched --only")
with concurrent.futures.ThreadPoolExecutor(max_workers=4) as executor:
    list(executor.map(trial, jobs))
