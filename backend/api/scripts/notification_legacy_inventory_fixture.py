#!/usr/bin/env python3
"""在已核验归属的本机独立库，用只读 CTE 复验清点口径。"""

import csv
import io
import os
import re
import subprocess
import sys
from pathlib import Path

fixtures = """
jobs_fixture(id, worker, state, args) AS (
  SELECT id, 'GroupherServer.Jobs.AccountEvent', state, '{"type":"follow","version":1}'::jsonb
  FROM (VALUES (1,'executing'), (2,'retryable'), (3,'discarded'), (4,'completed'), (8,'retryable')) AS j(id,state)
  UNION ALL
  SELECT id, 'GroupherServer.Jobs.CMSMentionNotifier', state,
         jsonb_build_object('event_id', event_id)
  FROM (VALUES
    (5,'cancelled','00000000-0000-0000-0000-000000000001'),
    (6,'executing','00000000-0000-0000-0000-000000000002'),
    (7,'available','malformed')
  ) AS j(id,state,event_id)
),
sources_fixture(id, operation_ref, payload_version, type, expected_routes, dispatch_status, available_at) AS (
  SELECT '00000000-0000-0000-0000-000000000009'::uuid,
         '00000000-0000-0000-0000-000000000008'::uuid, 1, 'post_comment_noticed',
         jsonb_build_object('unused_reason','原事务已登记评论 Outbox'), 'dispatched', now()
  UNION ALL
  SELECT '00000000-0000-0000-0000-000000000010'::uuid,
         '00000000-0000-0000-0000-000000000008'::uuid, 1, 'user_followed', '{}'::jsonb, 'failed', now()
),
outbox_fixture(id,event,resource_type,resource_id,operation_ref,data,status,locked_at,available_at) AS (
  SELECT ('00000000-0000-0000-0000-00000000000' || digit)::uuid,
         event, 'comment_notice', '00000000-0000-0000-0000-000000000009',
         ('00000000-0000-0000-0000-00000000000' || operation)::uuid,
         jsonb_build_object('origin_ref','00000000-0000-0000-0000-000000000009'),
         status, now() - lease_age, now() + delay
  FROM (VALUES
    (1,'mention.notify',8,'failed',interval '0s',interval '0s'),
    (2,'comment.inbox_delivery',8,'executing',interval '5s',interval '0s'),
    (3,'comment.inbox_delivery',7,'executing',interval '3min',interval '0s'),
    (4,'comment.inbox_delivery',8,'completed',interval '0s',interval '0s'),
    (5,'comment.inbox_delivery',8,'pending',interval '0s',interval '5min'),
    (6,'mention.notify',8,'completed',interval '0s',interval '0s'),
    (7,'comment.inbox_delivery',8,'executing',NULL::interval,interval '0s')
  ) AS o(digit,event,operation,status,lease_age,delay)
),
work_fixture(id,listener_key,status,available_at,lease_until) AS (
  SELECT id,'follow_notice',status,now(),now() + duration
  FROM (VALUES
    (1,'claimed',interval '1min'), (2,'claimed',interval '-1min'),
    (3,'failed',interval '0s'), (4,'completed',interval '0s')
  ) AS w(id,status,duration)
),
"""
expected = {
    ("oban", "1"): ("legacy_account_unverified", "in_flight"),
    ("oban", "2"): ("legacy_account_unverified", "failed_waiting"),
    ("oban", "3"): ("legacy_account_unverified", "failed_terminal"),
    ("oban", "4"): ("legacy_account_unverified", "job_result_only"),
    ("oban", "5"): ("legacy_mention_unverified", "cancelled_not_delivered"),
    ("oban", "6"): ("comment_original_ref", "in_flight"),
    ("oban", "7"): ("mention_job_unresolved", "waiting"),
    ("oban", "8"): ("legacy_account_unverified", "failed_waiting"),
    ("outbox", "00000000-0000-0000-0000-000000000001"): ("legacy_mention_unverified", "failed_waiting"),
    ("outbox", "00000000-0000-0000-0000-000000000002"): ("comment_original_ref", "in_flight"),
    ("outbox", "00000000-0000-0000-0000-000000000003"): ("comment_unverified", "expired_not_drained"),
    ("outbox", "00000000-0000-0000-0000-000000000004"): ("comment_original_ref", "source_completed"),
    ("outbox", "00000000-0000-0000-0000-000000000005"): ("comment_original_ref", "backoff"),
    ("outbox", "00000000-0000-0000-0000-000000000006"): ("legacy_mention_unverified", "unverified_result"),
    ("outbox", "00000000-0000-0000-0000-000000000007"): ("comment_original_ref", "in_flight_unknown_lease"),
    ("event_hub", "1"): ("follow_notice", "in_flight"),
    ("event_hub", "2"): ("follow_notice", "expired_not_drained"),
    ("event_hub", "3"): ("follow_notice", "failed_terminal"),
    ("event_hub", "4"): ("follow_notice", "source_completed"),
    ("event_hub_source", "00000000-0000-0000-0000-000000000010"): ("user_followed", "failed_waiting"),
}


def main():
    [database] = sys.argv[1:]
    if not re.fullmatch(r"groupher_[a-z0-9_]+_test", database) or database == "groupher_server_test":
        raise SystemExit("只接受已登记归属的本机独立测试库名。")
    query = Path(__file__).with_name("notification_legacy_inventory.sql").read_text()
    sources = {
        "cms.outbox_events": "outbox_fixture",
        "public.event_hub_events": "sources_fixture",
        "public.oban_jobs": "jobs_fixture",
        "public.event_hub_work_items": "work_fixture",
    }
    for table, fixture in sources.items():
        query = query.replace(table, fixture)
    query = query.replace("WITH outbox AS (", "WITH " + fixtures + "outbox AS (", 1)
    environment = os.environ.copy()
    for name in ("PGHOSTADDR", "PGSERVICE", "PGSERVICEFILE", "PGOPTIONS"):
        environment.pop(name, None)
    command = [
        "psql", "-X", "-w", "-q", "--csv", "-U", "postgres", "-h", "127.0.0.1",
        "-p", "5432", "-d", database, "-v", f"expected_db={database}",
    ]
    result = subprocess.run(command, input=query, text=True, capture_output=True, check=True, env=environment)
    rows = list(csv.DictReader(io.StringIO(result.stdout)))
    actual = {(row["layer"], row["ref"]): (row["category"], row["disposition"]) for row in rows}
    if len(rows) != len(expected) or actual != expected:
        raise SystemExit(f"分类不符：{actual}")
    retry_counts = [row["group_count"] for row in rows if row["layer"] == "oban" and row["ref"] in {"2", "8"}]
    if retry_counts != ["2", "2"]:
        raise SystemExit(f"旧关注退避分组计数不符：{retry_counts}")
    print(f"{len(rows)} 条夹具分类通过。活跃、失败、过期和无证均未计入业务完成。")


if __name__ == "__main__":
    main()
