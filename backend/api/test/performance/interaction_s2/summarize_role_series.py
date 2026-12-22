#!/usr/bin/env python3
"""汇总 S2 原生消费者累计采样，分别计算 Todo 和 Progress 代次的产消差。"""
import argparse
import gzip
import json
from pathlib import Path


def read_report(path):
    opener = gzip.open if path.suffix == ".gz" else open
    with opener(path, "rt", encoding="utf-8") as file:
        return json.load(file)


def ratio(numerator, denominator):
    return round(numerator / denominator, 3) if denominator else None


def metric_delta(first, last, role, metric, field):
    key = f"{role}/{metric}"
    if key not in last.get("role_metrics", {}):
        return None
    return last["role_metrics"][key][field] - first.get("role_metrics", {}).get(key, {}).get(field, 0)


def summarize_window(window):
    snapshots = sorted(
        (sample["role_snapshot"] for sample in window["pending_samples"] if sample.get("role_snapshot")),
        key=lambda snapshot: snapshot["sampled_at_ms"],
    )
    if len(snapshots) < 2:
        raise ValueError("至少需要两个有效角色采样")
    first, last = snapshots[0], snapshots[-1]
    seconds = (last["sampled_at_ms"] - first["sampled_at_ms"]) / 1000
    if seconds <= 0:
        raise ValueError("角色采样时间未推进")

    rows = []
    for collection, input_field, completed_field, unit in (
        ("todos", "total", "completed", "todo"),
        ("progress", "requested", "applied", "generation"),
    ):
        before = {row["role"]: row for row in first[collection]}
        after = {row["role"]: row for row in last[collection]}
        for role, end in sorted(after.items()):
            start = before.get(role, {})
            inputs = int(end[input_field]) - int(start.get(input_field, 0))
            completed = int(end[completed_field]) - int(start.get(completed_field, 0))
            jobs = metric_delta(first, last, role, "job", "count")
            sql = metric_delta(first, last, role, "sql", "count")
            query_us = metric_delta(first, last, role, "sql", "duration_us")
            queue_us = metric_delta(first, last, role, "sql", "queue_us")
            batches = metric_delta(first, last, role, "claim_batch", "count")
            claimed = metric_delta(first, last, role, "claimed_rows", "count")
            samples = [
                row for snapshot in snapshots for row in snapshot[collection] if row["role"] == role
            ]
            pending_field = "pending" if unit == "todo" else "pending_targets"
            rows.append({
                "role": role,
                "unit": unit,
                "input_per_s": ratio(inputs, seconds),
                "completion_per_s": ratio(completed, seconds),
                "net_uncovered_per_s": ratio(inputs - completed, seconds),
                "jobs_per_s": ratio(jobs, seconds) if jobs is not None else None,
                "completed_per_finished_job": ratio(completed, jobs),
                "nonempty_claim_batches_per_s": ratio(batches, seconds) if batches is not None else None,
                "claimed_rows_per_batch": ratio(claimed, batches) if claimed is not None else None,
                "sql_per_nonempty_claim_batch": ratio(sql, batches) if sql is not None else None,
                "peak_pending_rows": max(row[pending_field] for row in samples),
                "peak_oldest_age_ms": max((row["oldest_age_ms"] or 0 for row in samples), default=0),
                "sql_per_finished_job": ratio(sql, jobs) if sql is not None else None,
                "query_ms_per_finished_job": ratio(query_us / 1000, jobs) if query_us is not None else None,
                "queue_ms_per_finished_job": ratio(queue_us / 1000, jobs) if queue_us is not None else None,
                "oldest_age_ms": end["oldest_age_ms"],
                "max_generation_gap": end.get("max_generation_gap"),
            })
    return {
        "mode": window["mode"],
        "lanes": window["lanes"],
        "sample_seconds": seconds,
        "samples": len(snapshots),
        "source_per_s": ratio(last["sources"]["total"] - first["sources"]["total"], seconds),
        "dispatched_per_s": ratio(last["sources"]["dispatched"] - first["sources"]["dispatched"], seconds),
        "roles": rows,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path)
    args = parser.parse_args()
    report = read_report(args.report)
    print(json.dumps([summarize_window(window) for window in report["windows"]], ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
