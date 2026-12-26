"""MSG1.4/1.5 独立测试库探针。仅运行在本 checkout 的受管空消息库。"""

import argparse
import json
from pathlib import Path
import shutil
import subprocess
import time


ROOT = Path(__file__).resolve().parents[3]
TARGET = ROOT / "local/dev-hub/config/database-target.json"
TABLES = (
    "message_members", "messages", "notice_reasons", "notice_facts",
    "unread_summaries", "notice_waits", "notice_deliveries", "read_receipts",
)
RELATIONS = ", ".join("messaging." + table for table in TABLES)
SIZES = ", ".join("'messaging." + table + "'::regclass" for table in TABLES)
MIN_FREE_BYTES = 12 * 1024**3


class Database:
    def __init__(self, target):
        self.client = subprocess.Popen(
            ["psql", "-XqAt", "-v", "ON_ERROR_STOP=1", "-U", "postgres",
             "-h", "127.0.0.1", "-p", "5432", "-d", target],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
        )

    def query(self, sql):
        self.client.stdin.write(sql.rstrip(";") + ";\n\\echo __msg1_end__\n")
        self.client.stdin.flush()
        output = []
        for line in self.client.stdout:
            if line.rstrip() == "__msg1_end__":
                return "\n".join(output)
            output.append(line.rstrip("\n"))
        raise RuntimeError("独立探针连接中断")

    def close(self):
        self.client.stdin.close()
        self.client.wait()


def verify():
    config = json.loads(TARGET.read_text())
    target = config["targets"]["test"]
    if target["hostname"] != "127.0.0.1" or target["port"] != 5432:
        raise RuntimeError("只接受受管本地测试库")
    if not target["database"].endswith("_" + config["worktreeId"] + "_test"):
        raise RuntimeError("库名与本树不符")
    db = Database(target["database"])
    identity = json.loads(db.query("""
        SELECT json_build_object('database', current_database(), 'owner',
          shobj_description(oid, 'pg_database')::json, 'host', host(inet_server_addr()),
          'port', inet_server_port()) FROM pg_database WHERE datname=current_database()
    """))
    marker = identity["owner"]
    if not (identity["database"] == target["database"] and identity["host"] == "127.0.0.1"
            and identity["port"] == 5432 and marker["namespace"] == "groupher-devhub"
            and marker["worktreeId"] == config["worktreeId"] and marker["purpose"] == "test"):
        raise RuntimeError("归属验证失败")
    if db.query("SELECT count(*) FROM pg_stat_activity WHERE datname=current_database() AND backend_type='client backend' AND pid<>pg_backend_pid()") != "0":
        raise RuntimeError("目标库有其他连接")
    if db.query("SELECT count(*) FROM public.schema_migrations WHERE version=20261226010200") != "1":
        raise RuntimeError("缺少 MSG1.2 迁移")
    db.query("BEGIN; SET LOCAL lock_timeout='5s'; LOCK TABLE "+RELATIONS+" IN ACCESS EXCLUSIVE MODE")
    if any(db.query(f"SELECT EXISTS (SELECT 1 FROM messaging.{t})") != "f" for t in TABLES):
        raise RuntimeError("消息夹具必须为空")
    if int(db.query("SELECT count(*) FROM accounts.users")) < 3:
        raise RuntimeError("需要三个已登记的本地合成账号")
    db.query("SET TIME ZONE 'UTC'; SET statement_timeout='180s'; SET lock_timeout='10s'")
    return db


def percentile(values, percent):
    return sorted(values)[max(0, (len(values) * percent + 99) // 100 - 1)]


def measure(db, label, sql, trials=20):
    result = db.query(sql)
    samples = []
    for _ in range(trials):
        start = time.perf_counter()
        if db.query(sql) != result:
            raise ValueError(f"{label} 结果不稳定")
        samples.append(round((time.perf_counter() - start) * 1000, 3))
    plan = json.loads(db.query("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " + sql))[0]
    root = plan["Plan"]
    nodes = []

    def walk(node):
        nodes.append({"node": node["Node Type"], "index": node.get("Index Name"),
                      "rows": node["Actual Rows"], "loops": node["Actual Loops"],
                      "filtered": node.get("Rows Removed by Filter", 0)})
        for child in node.get("Plans", []):
            walk(child)

    walk(root)
    print(json.dumps({"label": label, "trials": trials, "p95_ms": percentile(samples, 95),
                      "p99_ms": percentile(samples, 99), "rows": len(result.splitlines()),
                      "plan": nodes, "execution_ms": plan["Execution Time"],
                      "blocks": [root.get("Shared Hit Blocks"), root.get("Shared Read Blocks")]}), flush=True)
    return result


def footprint(db):
    return json.loads(db.query(f"""
        SELECT json_build_object('total', sum(pg_total_relation_size(oid)),
          'indexes', sum(pg_indexes_size(oid)), 'wal', pg_current_wal_insert_lsn()::text)
        FROM pg_class WHERE oid IN ({SIZES})
    """))


def usage(db, scenario, start, before, rows):
    after = footprint(db)
    wal = int(db.query(f"SELECT pg_wal_lsn_diff('{after['wal']}', '{before['wal']}')"))
    print(json.dumps({"label": scenario, "seconds": round(time.perf_counter()-start, 3),
                      "activities": rows, "bytes": after["total"]-before["total"],
                      "index_bytes": after["indexes"]-before["indexes"], "cluster_wal_bytes": wal}),
          flush=True)


def clear(db):
    db.query("ROLLBACK")


def seed(db, groups, size, single=False):
    mixed = groups == 50000
    total = groups * size - int(mixed)
    target = "((n.occurrence_ref::bigint-1)/6)*3 + CASE WHEN (n.occurrence_ref::bigint-1)%6=0 THEN 1 WHEN (n.occurrence_ref::bigint-1)%6<3 THEN 2 ELSE 3 END" if mixed else f"(n.occurrence_ref::bigint-1)/{size}+1"
    generation = "CASE WHEN (n.occurrence_ref::bigint-1)%6=0 THEN 1 WHEN (n.occurrence_ref::bigint-1)%6<3 THEN (n.occurrence_ref::bigint-1)%6 ELSE (n.occurrence_ref::bigint-1)%6-2 END" if mixed else f"(n.occurrence_ref::bigint-1)%{size}+1"
    latest = "(g-1)%3+1" if mixed else str(size)
    if shutil.disk_usage(ROOT).free < MIN_FREE_BYTES:
        raise RuntimeError("剩余磁盘不足")
    owner, actor1, actor2 = map(int, db.query("SELECT id FROM accounts.users ORDER BY id LIMIT 3").splitlines())
    start, before = time.perf_counter(), footprint(db)
    group_count = total if single else groups
    sql = f"""
        INSERT INTO messaging.notice_facts
          (recipient_id,scope_type,scope_ref,occurrence_type,occurrence_ref,occurred_at,inserted_at,updated_at)
        SELECT {owner},'binding',101,'comment',i::text,
            TIMESTAMPTZ '2026-01-01 00:00:00+00' + (i % 100000) * INTERVAL '1 second',
            now(),now() FROM generate_series(1,{total}) AS i;
        INSERT INTO messaging.notice_reasons
          (notice_id,type,instance_ref,source_revision,role_state,authorization_state,
           inbox_generation,confirmed_at,inserted_at,updated_at)
        SELECT id,'reply',occurrence_ref,1,'proven','allowed',1,now(),now(),now()
          FROM messaging.notice_facts;
    """
    if single:
        sql += """
        INSERT INTO messaging.messages
          (recipient_id,scope_type,scope_ref,shape,stream,single_notice_id,activity_at,
           visible,unread,inserted_at,updated_at)
        SELECT recipient_id,scope_type,scope_ref,'single','notification',id,occurred_at,
            true,true,now(),now() FROM messaging.notice_facts;
        INSERT INTO messaging.message_members
          (notice_id,message_id,recipient_id,scope_type,scope_ref,shape,single_notice_id,
           actor_id,occurred_at,inserted_at,updated_at)
        SELECT n.id,m.id,n.recipient_id,n.scope_type,n.scope_ref,'single',n.id,
            CASE WHEN n.occurrence_ref::bigint%2=0 THEN {actor1} ELSE {actor2} END,
            n.occurred_at,now(),now()
        FROM messaging.notice_facts n JOIN messaging.messages m ON m.single_notice_id=n.id;
        """.format(actor1=actor1, actor2=actor2)
    else:
        sql += f"""
        INSERT INTO messaging.messages
          (recipient_id,scope_type,scope_ref,shape,stream,group_type,target_type,target_ref,
           latest_generation,read_through,visible,unread,activity_at,inserted_at,updated_at)
        SELECT {owner},'binding',101,'group','notification','reply','comment',g::text,
               {latest},0,true,true,now(),now(),now() FROM generate_series(1,{groups}) AS g;
        INSERT INTO messaging.message_members
          (notice_id,message_id,recipient_id,scope_type,scope_ref,shape,generation,
           actor_id,occurred_at,inserted_at,updated_at)
        SELECT n.id,m.id,n.recipient_id,n.scope_type,n.scope_ref,'group',
            {generation},
            CASE WHEN n.occurrence_ref::bigint%2=0 THEN {actor1} ELSE {actor2} END,
            n.occurred_at,now(),now()
        FROM messaging.notice_facts n JOIN messaging.messages m
          ON m.target_ref=({target})::text;
        UPDATE messaging.messages m SET activity_at=s.latest
          FROM (SELECT message_id,max(occurred_at) latest FROM messaging.message_members
                GROUP BY message_id) s WHERE s.message_id=m.id;
        """
    sql += f"""
        INSERT INTO messaging.unread_summaries
          (recipient_id,stream,visible_unread_count,inserted_at,updated_at)
          VALUES ({owner},'notification',{group_count},now(),now());
        ANALYZE messaging.messages;
        ANALYZE messaging.message_members;
    """
    db.query(sql)
    usage(db, f"seed-{groups}x{size}-{'single' if single else 'group'}", start, before, total)
    assert db.query("SELECT count(*) FROM messaging.message_members") == str(total)
    assert db.query("SELECT count(*) FROM messaging.notice_reasons") == str(total)
    assert db.query("SELECT count(*) FROM messaging.messages") == str(group_count)
    if mixed:
        assert db.query("SELECT latest_generation,count(*) FROM messaging.messages GROUP BY latest_generation ORDER BY 1") == "1|16667\n2|16667\n3|16666"
    return owner


def extras(db, owner, total):
    db.query(f"""
    INSERT INTO messaging.notice_facts
      (recipient_id,scope_type,scope_ref,occurrence_type,occurrence_ref,occurred_at,inserted_at,updated_at)
    SELECT {owner},'binding',101,'comment',({total}+g)::text,
           TIMESTAMPTZ '2026-02-01 00:00:00+00' + g*INTERVAL '1 second',now(),now()
      FROM generate_series(1,21) g;
    INSERT INTO messaging.notice_reasons
      (notice_id,type,instance_ref,source_revision,role_state,authorization_state,
       inbox_generation,confirmed_at,inserted_at,updated_at)
    SELECT id,'reply',occurrence_ref,1,'proven','allowed',1,now(),now(),now()
      FROM messaging.notice_facts WHERE occurrence_ref::bigint>{total};
    INSERT INTO messaging.messages
      (recipient_id,scope_type,scope_ref,shape,stream,group_type,target_type,target_ref,
       latest_generation,read_through,visible,unread,activity_at,inserted_at,updated_at)
    SELECT {owner},'binding',101,'group','notification','reply','comment',
           (occurrence_ref::bigint-{total}+50)::text,1,0,true,true,occurred_at,now(),now()
      FROM messaging.notice_facts WHERE occurrence_ref::bigint>{total};
    INSERT INTO messaging.message_members
      (notice_id,message_id,recipient_id,scope_type,scope_ref,shape,generation,
       actor_id,occurred_at,inserted_at,updated_at)
    SELECT n.id,m.id,n.recipient_id,n.scope_type,n.scope_ref,'group',1,
           (SELECT min(id) FROM accounts.users WHERE id>{owner}),n.occurred_at,now(),now()
      FROM messaging.notice_facts n JOIN messaging.messages m
        ON m.target_ref=(n.occurrence_ref::bigint-{total}+50)::text
      WHERE n.occurrence_ref::bigint>{total};
    """)


def stale_read(db, hidden):
    # 未追平时读全部活动归属作为基准，整页旧候选不能证明后续为空。
    stale = db.query("""
        SELECT id FROM messaging.messages WHERE visible ORDER BY activity_at DESC,id DESC LIMIT 20
    """).splitlines()
    if hidden == 9000:
        assert len(stale) == 20
        assert db.query("SELECT count(*) FROM messaging.message_members WHERE visible AND message_id IN ("+",".join(stale)+")") == "0"
    sql = """
      SELECT message_id AS id,max(occurred_at) AS activity_at
      FROM messaging.message_members WHERE active AND visible
      GROUP BY message_id ORDER BY activity_at DESC,id DESC
    """
    rows = measure(db, f"stale-{hidden}-visible", sql, trials=20).splitlines()
    assert len(rows) == (51 if hidden<10000 else 1)
    # 候选顺序和可见排序分别核对。全量对照保留于本地，追平后逐项比较。
    return rows


def hide(db, hidden):
    before = footprint(db)
    start = time.perf_counter()
    changed = db.query(f"""
        WITH removed AS (
        UPDATE messaging.message_members mm SET visible=false FROM messaging.messages m
        WHERE mm.message_id=m.id AND mm.visible
          AND (m.target_ref::bigint>51 OR
            (m.target_ref::bigint<=50 AND mm.generation>{10000-hidden}))
        RETURNING mm.notice_id
      ) SELECT count(*) FROM removed;
    """)
    expected = stale_read(db, hidden)
    db.query("""
      WITH visible AS (
        SELECT message_id,max(occurred_at) AS latest FROM messaging.message_members
        WHERE active AND visible GROUP BY message_id
      )
      UPDATE messaging.messages m SET activity_at=v.latest,visible=v.latest IS NOT NULL,
             unread=v.latest IS NOT NULL
      FROM (SELECT s.id, visible.latest FROM messaging.messages s
            LEFT JOIN visible ON visible.message_id=s.id) v
      WHERE v.id=m.id;
      UPDATE messaging.unread_summaries SET visible_unread_count=(
        SELECT count(*) FROM messaging.messages WHERE visible AND unread);
        ANALYZE messaging.messages;
      ANALYZE messaging.message_members;
    """)
    assert db.query("SELECT id,activity_at FROM messaging.messages WHERE visible ORDER BY activity_at DESC,id DESC").splitlines() == expected
    usage(db, f"hide-{hidden}", start, before, int(changed))
    assert db.query("SELECT count(*) FROM messaging.messages WHERE closed_at IS NULL") == "71"


def compare(db, owner, label):
    base = f"recipient_id={owner} AND stream='notification' AND visible"
    order = " ORDER BY activity_at DESC, id DESC"
    cursor = f"SELECT id,activity_at FROM messaging.messages WHERE {base}" + order
    expected = db.query("""
      SELECT message_id AS id,max(occurred_at) AS activity_at
        FROM messaging.message_members WHERE active AND visible
        GROUP BY message_id ORDER BY activity_at DESC,id DESC
    """).splitlines()
    actual = measure(db, label+"-cursor", cursor+" LIMIT 20").splitlines()
    assert actual == expected[:20]
    if len(actual) == 20:
        last, stamp = actual[-1].split("|")
        tail = f" AND (activity_at,id)<(TIMESTAMPTZ '{stamp}',{int(last)})"
        second = measure(db, label+"-cursor-2",
                         f"SELECT id,activity_at FROM messaging.messages WHERE {base}" + tail + order+" LIMIT 20")
        assert second.splitlines() == expected[20:40]
    summary = db.query("SELECT visible_unread_count FROM messaging.unread_summaries")
    assert int(summary) == len(expected)
    print(json.dumps({"label": label+"-correctness", "visible": len(expected),
        "summary": int(summary), "top": actual[:1]}), flush=True)
    if not actual:
        return
    group_id = int(actual[0].split("|")[0])
    latest = f"""
        SELECT notice_id,actor_id,occurred_at FROM messaging.message_members
        WHERE message_id={group_id} AND active AND visible
        ORDER BY occurred_at DESC,notice_id DESC LIMIT 1
    """
    latest_row = measure(db, label+"-latest", latest)
    hidden = db.query(f"SELECT count(*) FROM messaging.message_members WHERE message_id={group_id} AND NOT visible")
    print(json.dumps({"label": label+"-latest-check", "hidden": int(hidden), "latest": latest_row}), flush=True)
    sample = db.query("""
        SELECT m.id FROM messaging.messages m WHERE m.visible AND m.shape='group'
          AND m.target_ref='1'
    """)
    if sample:
        stats = f"""
          SELECT count(*),count(DISTINCT actor_id),max(generation)
          FROM messaging.message_members WHERE message_id={int(sample)} AND active AND visible
        """
        outcome = measure(db,label+"-stats",stats)
        preview = measure(db,label+"-actors",f"""
          SELECT actor_id,max(occurred_at) AS latest FROM messaging.message_members
          WHERE message_id={int(sample)} AND active AND visible AND actor_id IS NOT NULL
          GROUP BY actor_id ORDER BY latest DESC,actor_id DESC LIMIT 3
        """)
        check = db.query(f"""
          SELECT generation,actor_id,occurred_at FROM messaging.message_members
          WHERE message_id={int(sample)} AND active AND visible ORDER BY generation
        """).splitlines()
        records = [r.split("|") for r in check]
        actors = {int(r[1]) for r in records}
        assert outcome == f"{len(records)}|{len(actors)}|{max(int(r[0]) for r in records)}"
        calculated = sorted([(max(r[2] for r in records if int(r[1]) == actor), actor) for actor in actors],reverse=True)
        assert preview.splitlines() == [str(actor)+"|"+stamp for stamp,actor in calculated[:3]]
        print(json.dumps({"label": label+"-member-check", "stats": outcome, "actors": len(actors)}),flush=True)


def hot(db):
    owner = seed(db, 50, 10000)
    extras(db, owner, 500000)
    for hidden in (9000, 9900, 10000):
        hide(db, hidden)
        compare(db, owner, f"hot-{hidden}")
        assert int(db.query("SELECT count(*) FROM messaging.message_members WHERE visible")) == 50*(10000-hidden)+1
    clear(db)


def batch(db, owner, actor1, actor2, start, size, single):
    sql = f"""
      CREATE TEMP TABLE msg1_batch ON COMMIT DROP AS
        WITH new_facts AS (
          INSERT INTO messaging.notice_facts
            (recipient_id,scope_type,scope_ref,occurrence_type,occurrence_ref,occurred_at,inserted_at,updated_at)
          SELECT {owner},'binding',101,'comment',i::text,
              TIMESTAMPTZ '2026-01-01 00:00:00+00' + i * INTERVAL '1 second',
              now(),now() FROM generate_series({start+1},{start+size}) i
          RETURNING id,recipient_id,scope_type,scope_ref,occurrence_ref,occurred_at
        ) SELECT * FROM new_facts;
      INSERT INTO messaging.notice_reasons
        (notice_id,type,instance_ref,source_revision,role_state,authorization_state,
         inbox_generation,confirmed_at,inserted_at,updated_at)
      SELECT id,'reply',occurrence_ref,1,'proven','allowed',1,now(),now(),now()
      FROM msg1_batch;
    """
    ids = "SELECT * FROM msg1_batch"
    if single:
        sql += f"""
        INSERT INTO messaging.messages
         (recipient_id,scope_type,scope_ref,shape,stream,single_notice_id,activity_at,
          visible,unread,inserted_at,updated_at)
        SELECT recipient_id,scope_type,scope_ref,'single','notification',id,occurred_at,
           true,true,now(),now() FROM ({ids}) n;
        INSERT INTO messaging.message_members
          (notice_id,message_id,recipient_id,scope_type,scope_ref,shape,single_notice_id,
           actor_id,occurred_at,inserted_at,updated_at)
        SELECT n.id,m.id,n.recipient_id,n.scope_type,n.scope_ref,'single',n.id,
           CASE WHEN n.occurrence_ref::bigint%2=0 THEN {actor1} ELSE {actor2} END,
           n.occurred_at,now(),now()
          FROM ({ids}) n JOIN messaging.messages m ON m.single_notice_id=n.id;
        UPDATE messaging.unread_summaries SET visible_unread_count=visible_unread_count+{size}
          WHERE recipient_id={owner} AND stream='notification';
        """
    else:
        sql += f"""
        SELECT id FROM messaging.messages WHERE recipient_id={owner} AND target_ref='1' FOR UPDATE;
        INSERT INTO messaging.message_members
          (notice_id,message_id,recipient_id,scope_type,scope_ref,shape,generation,
           actor_id,occurred_at,inserted_at,updated_at)
        SELECT n.id,m.id,n.recipient_id,n.scope_type,n.scope_ref,'group',n.occurrence_ref::bigint,
           CASE WHEN n.occurrence_ref::bigint%2=0 THEN {actor1} ELSE {actor2} END,
           n.occurred_at,now(),now()
          FROM ({ids}) n JOIN messaging.messages m ON m.recipient_id=n.recipient_id
            AND m.target_ref='1' AND m.shape='group' AND m.closed_at IS NULL;
        UPDATE messaging.messages SET latest_generation={start+size},
          activity_at=TIMESTAMPTZ '2026-01-01 00:00:00+00'+{start+size}*INTERVAL '1 second',
          visible=true,unread=true WHERE recipient_id={owner} AND target_ref='1';
        """
    db.query(sql+"DROP TABLE msg1_batch;")


def append(db, single):
    label = "append-single" if single else "append-group"
    owner, actor1, actor2 = map(int, db.query("SELECT id FROM accounts.users ORDER BY id LIMIT 3").splitlines())
    start, before = time.perf_counter(), footprint(db)
    db.query(f"""
      INSERT INTO messaging.unread_summaries
        (recipient_id,stream,visible_unread_count,inserted_at,updated_at)
        VALUES ({owner},'notification',{0 if single else 1},now(),now())
    """)
    if not single:
        db.query(f"""
          INSERT INTO messaging.messages
            (recipient_id,scope_type,scope_ref,shape,stream,group_type,target_type,target_ref,
             latest_generation,read_through,visible,unread,activity_at,inserted_at,updated_at)
          VALUES ({owner},'binding',101,'group','notification','reply','comment','1',0,0,
                  false,false,NULL,now(),now())
        """)
    duration = []
    for offset in range(0, 1_000_000, 10_000):
        if shutil.disk_usage(ROOT).free < MIN_FREE_BYTES:
            raise RuntimeError("剩余磁盘不足")
        t = time.perf_counter()
        batch(db, owner, actor1, actor2, offset, 10_000, single)
        duration.append(round((time.perf_counter()-t)*1000,3))
        if offset in [90000, 490000, 990000]:
            usage(db,label+"-progress",start,before,offset+10000)
    db.query("ANALYZE messaging.messages; ANALYZE messaging.message_members")
    print(json.dumps({"label":label, "batches":len(duration),"batch_size":10000,
                      "p95_ms":percentile(duration,95),"p99_ms":percentile(duration,99)}), flush=True)
    assert db.query("SELECT count(*) FROM messaging.message_members") == "1000000"
    assert db.query("SELECT count(*) FROM messaging.notice_reasons") == "1000000"
    assert db.query("SELECT count(*) FROM messaging.notice_facts") == "1000000"
    assert db.query("SELECT sum(visible_unread_count) FROM messaging.unread_summaries") == ("1000000" if single else "1")
    if not single:
        assert db.query("SELECT latest_generation FROM messaging.messages") == "1000000"
    compare(db, owner, label)
    clear(db)


def projection(db):
    owner = seed(db, 1, 1000000)
    message = int(db.query("SELECT id FROM messaging.messages"))
    base = f"""
        SELECT actor_id,count(*) AS activities,max(occurred_at) AS latest,
               max(generation) AS highest FROM messaging.message_members
        WHERE message_id={message} AND active AND visible AND actor_id IS NOT NULL
        GROUP BY actor_id
    """
    original = measure(db, "projection-baseline", base + " ORDER BY actor_id")
    start, before = time.perf_counter(), footprint(db)
    db.query("""
      CREATE INDEX probe_actor_cover ON messaging.message_members
        (message_id, actor_id, occurred_at DESC, notice_id DESC)
        INCLUDE (generation) WHERE active AND visible AND actor_id IS NOT NULL;
      ANALYZE messaging.message_members
    """)
    usage(db, "projection-cover-build", start, before, 1000000)
    assert measure(db, "projection-cover", base + " ORDER BY actor_id") == original
    known_actors = [int(a.split("|")[0]) for a in original.splitlines()]
    ordered = f"""
      SELECT actor_id, occurred_at FROM (
        SELECT a.actor_id, latest.occurred_at FROM (VALUES {','.join(f'({a})' for a in known_actors)}) a(actor_id)
        JOIN LATERAL (
          SELECT occurred_at FROM messaging.message_members mm
          WHERE mm.message_id={message} AND mm.actor_id=a.actor_id AND mm.active AND mm.visible
          ORDER BY occurred_at DESC,notice_id DESC LIMIT 1
        ) latest ON true
      ) s ORDER BY occurred_at DESC,actor_id DESC LIMIT 3
    """
    expected_preview = sorted([(line.split("|")[2], int(line.split("|")[0]))
                              for line in original.splitlines()],reverse=True)
    assert measure(db,"projection-bounded",ordered).splitlines() == [
        f"{actor}|{stamp}" for stamp,actor in expected_preview]
    db.query("""
      CREATE TEMP TABLE probe_actor (
        message_id bigint, actor_id bigint, visible_count bigint, latest timestamptz,
        highest bigint, revision bigint, PRIMARY KEY(message_id,actor_id)
      );
      CREATE INDEX probe_actor_latest ON probe_actor(message_id,latest DESC,actor_id DESC);
      CREATE TEMP TABLE probe_coverage (message_id bigint PRIMARY KEY, revision bigint, trusted boolean);
    """)
    def refresh(label):
        start, before = time.perf_counter(), footprint(db)
        db.query(f"""
          DELETE FROM probe_actor WHERE message_id={message};
          INSERT INTO probe_actor
            SELECT {message},s.actor_id,s.activities,s.latest,s.highest,m.revision
            FROM ({base}) s JOIN messaging.messages m ON m.id={message};
          INSERT INTO probe_coverage SELECT id,revision,true FROM messaging.messages WHERE id={message}
          ON CONFLICT(message_id) DO UPDATE SET revision=EXCLUDED.revision,trusted=true;
        """)
        usage(db,label,start,before,1000000)
        print(json.dumps({"label":label+"-temp","bytes":int(db.query("""
          SELECT pg_total_relation_size('probe_actor')+pg_total_relation_size('probe_coverage')
        """))}),flush=True)

    safe = f"""
      SELECT a.actor_id,a.visible_count,a.latest,a.highest
      FROM probe_actor a JOIN probe_coverage c ON c.message_id=a.message_id AND c.revision=a.revision
      JOIN messaging.messages m ON m.id=c.message_id AND m.revision=c.revision
      WHERE c.trusted AND m.visible AND m.recipient_id={owner} AND a.message_id={message}
    """
    refresh("projection-rebuild")
    assert measure(db,"projection-covered",safe+" ORDER BY actor_id") == original
    actors = measure(db,"projection-preview",safe+" ORDER BY latest DESC,actor_id DESC LIMIT 3")
    assert [int(r.split("|")[0]) for r in actors.splitlines()] == [a for _,a in expected_preview]
    invalidator = f"UPDATE probe_coverage SET trusted=false WHERE message_id={message}"
    db.query(invalidator)
    assert db.query(safe) == ""
    # 撤权后禁止使用旧投影。恢复覆盖证明后才可返回获准的参与者。
    hidden = known_actors[0]
    start, before = time.perf_counter(), footprint(db)
    db.query(f"""
      UPDATE messaging.message_members SET visible=false
      WHERE message_id={message} AND actor_id={hidden} AND active AND visible;
      UPDATE messaging.messages SET revision=revision+1 WHERE id={message}
    """)
    usage(db,"projection-hide-actor",start,before,500000)
    assert db.query(safe) == ""
    refresh("projection-rebuild-hidden")
    visible = db.query(safe+" ORDER BY actor_id")
    assert visible == db.query(base+" ORDER BY actor_id")
    assert len(visible.splitlines()) == 1 and int(visible.split("|")[0]) != hidden
    # 显示计数不受旧授权污染，全部隐藏时必须拒绝读取。
    db.query(invalidator)
    db.query(f"""
      UPDATE messaging.message_members SET visible=false WHERE message_id={message} AND visible;
      UPDATE messaging.messages SET revision=revision+1,visible=false,unread=false,activity_at=NULL WHERE id={message};
      UPDATE messaging.unread_summaries SET visible_unread_count=0 WHERE recipient_id={owner};
    """)
    assert db.query(safe)=="" and db.query(base)==""
    print(json.dumps({"label":"projection-authorization","stale_rejected":True,"hidden_actors":1,
                      "all_hidden_visible_rows":0,"open":db.query("SELECT count(*) FROM messaging.messages WHERE closed_at IS NULL")}),flush=True)
    clear(db)

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("scenario", choices=["hot", "ten", "small", "append-group", "append-single", "projection"])
    args = parser.parse_args()
    db = verify()
    try:
        print(json.dumps({"scenario":args.scenario, "head":subprocess.check_output(
          ["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(), "disk_free":shutil.disk_usage(ROOT).free,
          "database":db.query("select current_database()")}),flush=True)
        if args.scenario == "projection":
            projection(db)
        elif args.scenario == "hot":
            hot(db)
        elif args.scenario in ("ten","small"):
            dimensions = (10,100000) if args.scenario == "ten" else (50000,2)
            owner = seed(db,*dimensions)
            compare(db,owner,args.scenario)
            clear(db)
        else:
            append(db, args.scenario=="append-single")
        assert all(db.query(f"SELECT count(*) FROM messaging.{table}") == "0" for table in TABLES)
    finally:
        db.close()


if __name__ == "__main__":
    main()
