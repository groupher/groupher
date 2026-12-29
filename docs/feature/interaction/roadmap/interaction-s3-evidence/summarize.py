"""汇总 S3 的脱敏串行原始样本。python3 summarize.py baseline.ndjson candidate.ndjson"""

import json
import math
import sys
from collections import defaultdict


def groups(path):
    result = defaultdict(list)
    with open(path, encoding="utf-8") as stream:
        for line in stream:
            row = json.loads(line)
            # S3 初轮的事务内计数包含 BEGIN 和 COMMIT。
            # 保留原始样本，在汇总时派生修正后的阶段计数。
            if "transaction_control_sql" not in row:
                assert row["metrics"]["transactions"] == 2
                row["transaction_control_sql"] = 2
                row["transaction_sql"] -= 2
            phase_sql = sum(row[key] for key in ("before_sql", "transaction_sql", "after_sql"))
            assert phase_sql == row["metrics"]["sql-count"]
            assert row["transaction_control_sql"] == row["metrics"]["transactions"]
            if row["phase"] == "warmup":
                continue
            size = row["cycle"] if row["phase"] == "comment" else None
            key = (row["thread"], row["operation"], row["stage"], row["phase"], size)
            result[key].append(row)
    return result


def distribution(values):
    values = sorted(values)
    return {
        "min": values[0],
        "p50": values[math.ceil(len(values) * 0.50) - 1],
        "p95": values[math.ceil(len(values) * 0.95) - 1],
        "p99": values[math.ceil(len(values) * 0.99) - 1],
        "max": values[-1],
    }


def summary(rows):
    metrics = {
        key: distribution([row["metrics"][key] for row in rows])
        for key in ("sql-count", "query-us", "queue-us", "decode-us", "rows")
    }
    metrics.update({
        key: distribution([row[key] for row in rows])
        for key in ("request_us", "response_bytes", "before_sql", "transaction_sql", "after_sql", "transaction_control_sql")
    })
    return {"sample_count": len(rows), "documents": sorted({row["document"] for row in rows}), **metrics}


def main():
    baseline = groups(sys.argv[1])
    candidate = groups(sys.argv[2])
    assert baseline.keys() == candidate.keys()
    results = []
    for key in sorted(baseline):
        before = summary(baseline[key])
        after = summary(candidate[key])
        assert before["sample_count"] == after["sample_count"]
        assert before["documents"] == after["documents"]
        results.append({
            "thread": key[0], "operation": key[1], "stage": key[2],
            "phase": key[3], "size": key[4], "baseline": before, "candidate": after,
        })
    print(json.dumps(results, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
