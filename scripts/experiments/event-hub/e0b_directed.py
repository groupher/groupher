"""E0.B 隔离反例。只使用临时 SQLite 和内存替身，不装载应用配置或访问网络。"""

import json
import sqlite3
import tempfile
import unittest
from contextlib import contextmanager
from pathlib import Path


# 合成目标。键保留类型与原始分量，版本变化不能沿用旧请求。
TARGETS = {
    "asset": ("community_asset", 17, "asset-a", "r2", "object-a"),
    "upload": ("application_logo_upload", 17, "upload-a", "r2", "object-b"),
    "press": ("community", 3, "operation-a"),
    "press_child": ("community", 3, "parent-a"),
    "cdn": ("article", "article-a", "parent-a", "zone-a", "tag-a"),
    "review": ("request-a", "system", "snapshot-a"),
    "email": ("recipient-a", "notice-a", "email", "default"),
}


class Interrupted(Exception):
    """模拟进程在一次提交前后退出。"""


class DirectedTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "fixture.db"
        self.calls = []
        self.now = 1
        self.current = dict(TARGETS)
        with self.transaction() as db:
            db.execute("CREATE TABLE handoff (id TEXT PRIMARY KEY, confirmed INTEGER)")
            db.execute("""CREATE TABLE intent (
                key TEXT PRIMARY KEY, source TEXT NOT NULL, target TEXT NOT NULL,
                state TEXT NOT NULL, generation INTEGER NOT NULL DEFAULT 0,
                lease_until INTEGER, available_at INTEGER NOT NULL,
                expires_at INTEGER NOT NULL, attempt TEXT, receipt TEXT
            )""")
            db.execute("""CREATE TABLE recovery (
                key TEXT, generation INTEGER, actor TEXT, reason TEXT,
                PRIMARY KEY (key, generation)
            )""")

    @contextmanager
    def transaction(self):
        # 每次重新连接，恢复只能读取已提交数据。
        db = sqlite3.connect(self.path)
        db.row_factory = sqlite3.Row
        try:
            with db:
                db.execute("BEGIN IMMEDIATE")
                yield db
        finally:
            db.close()

    def handoff(self, kind, *, interrupt=False, target=None):
        target = target or TARGETS[kind]
        key = json.dumps([kind, *target], separators=(",", ":"))
        source = "source-" + kind
        with self.transaction() as db:
            db.execute("INSERT OR IGNORE INTO handoff VALUES (?, 0)", (source,))
            db.execute(
                """INSERT OR IGNORE INTO intent
                   (key, source, target, state, available_at, expires_at)
                   VALUES (?, ?, ?, 'pending', ?, ?)""",
                (key, source, json.dumps(target), self.now, 100),
            )
            if interrupt:
                raise Interrupted
            saved = db.execute("SELECT source, target FROM intent WHERE key=?", (key,)).fetchone()
            self.assertEqual((saved["source"], saved["target"]), (source, json.dumps(target)))
            db.execute("UPDATE handoff SET confirmed=1 WHERE id=?", (source,))
        return key

    def read(self, key):
        with self.transaction() as db:
            return db.execute("SELECT * FROM intent WHERE key=?", (key,)).fetchone()

    def claim(self, key):
        with self.transaction() as db:
            row = db.execute("SELECT * FROM intent WHERE key=?", (key,)).fetchone()
            if row["state"] == "claimed" and row["lease_until"] > self.now:
                return None
            if row["state"] not in ("pending", "claimed") or row["available_at"] > self.now:
                return None
            if not self.eligible(row):
                db.execute("UPDATE intent SET state='expired' WHERE key=?", (key,))
                return None
            generation = row["generation"] + 1
            db.execute(
                """UPDATE intent SET state='claimed', generation=?, lease_until=?
                   WHERE key=?""",
                (generation, self.now + 5, key),
            )
            return generation

    def eligible(self, row):
        kind = json.loads(row["key"])[0]
        return self.now < row["expires_at"] and json.loads(row["target"]) == list(
            self.current[kind]
        )

    def dispatch(self, key, generation, outcome):
        with self.transaction() as db:
            row = db.execute("SELECT * FROM intent WHERE key=?", (key,)).fetchone()
            if row["state"] != "claimed" or row["generation"] != generation:
                return False
            if row["lease_until"] <= self.now or not self.eligible(row):
                return False
            # 先持久化尝试，进程退出后不能把冻结状态当作可领取。
            attempt = json.dumps([key, generation])
            db.execute(
                "UPDATE intent SET state='unknown', attempt=? WHERE key=?", (attempt, key)
            )
        if outcome == "before_call":
            raise Interrupted
        self.calls.append(attempt)
        if outcome == "lost_response":
            raise Interrupted
        with self.transaction() as db:
            if outcome == "retry_after":
                # 替身明确拒绝且保证未受理，才允许延后重试。
                db.execute(
                    "UPDATE intent SET state='pending', available_at=? WHERE key=?",
                    (self.now + 7, key),
                )
            elif outcome == "rejected":
                db.execute("UPDATE intent SET state='failed' WHERE key=?", (key,))
            else:
                self.assertEqual(outcome, "accepted")
                db.execute(
                    "UPDATE intent SET state='accepted', receipt=? WHERE key=?",
                    (attempt, key),
                )
        return True

    def recover(self, key, generation, actor, reason):
        with self.transaction() as db:
            row = db.execute("SELECT * FROM intent WHERE key=?", (key,)).fetchone()
            if (
                actor != "authorized"
                or not reason.strip()
                or row["state"] != "failed"
                or row["generation"] != generation
                or not self.eligible(row)
            ):
                return False
            db.execute("INSERT INTO recovery VALUES (?, ?, ?, ?)", (key, generation, actor, reason))
            db.execute("UPDATE intent SET state='pending' WHERE key=?", (key,))
            return True

    def test_atomic_handoff_and_lost_wakeup(self):
        for kind in TARGETS:
            with self.assertRaises(Interrupted):
                self.handoff(kind, interrupt=True)
            with self.transaction() as db:
                self.assertIsNone(
                    db.execute("SELECT 1 FROM handoff WHERE id=?", ("source-" + kind,)).fetchone()
                )
            key = self.handoff(kind)
            self.assertEqual(self.handoff(kind), key)
            generation = self.claim(key)
            self.assertIsNone(self.claim(key))
            self.assertTrue(self.dispatch(key, generation, "accepted"))
            self.assertIsNone(self.claim(key))
            self.assertEqual(self.read(key)["state"], "accepted")
        self.assertEqual(len(self.calls), len(TARGETS))

    def test_stale_lease_and_changed_target(self):
        for kind in TARGETS:
            key = self.handoff(kind)
            old = self.claim(key)
            self.now += 5
            new = self.claim(key)
            self.assertFalse(self.dispatch(key, old, "accepted"))
            self.current[kind] += ("changed",)
            self.assertFalse(self.dispatch(key, new, "accepted"))
            self.now += 5
            self.assertIsNone(self.claim(key))
            self.assertEqual(self.read(key)["state"], "expired")
        self.assertEqual(self.calls, [])

    def test_unknown_survives_restart_and_deadline(self):
        for kind in TARGETS:
            for outcome in ("before_call", "lost_response"):
                with self.subTest(kind=kind, outcome=outcome):
                    self.now = 1
                    target = TARGETS[kind] + (outcome,)
                    self.current[kind] = target
                    key = self.handoff(kind, target=target)
                    generation = self.claim(key)
                    count = len(self.calls)
                    with self.assertRaises(Interrupted):
                        self.dispatch(key, generation, outcome)
                    self.now = 101
                    self.assertIsNone(self.claim(key))
                    self.assertFalse(self.recover(key, generation, "authorized", "retry"))
                    self.assertEqual(self.read(key)["state"], "unknown")
                    self.assertEqual(len(self.calls) - count, int(outcome == "lost_response"))

    def test_recovery_requires_current_generation_and_authority(self):
        for kind in TARGETS:
            key = self.handoff(kind)
            generation = self.claim(key)
            self.dispatch(key, generation, "rejected")
            self.assertFalse(self.recover(key, generation, "other", "reason"))
            self.assertFalse(self.recover(key, generation, "authorized", " "))
            self.assertFalse(self.recover(key, generation + 1, "authorized", "reason"))
            self.assertTrue(self.recover(key, generation, "authorized", "reason"))
            self.assertFalse(self.recover(key, generation, "authorized", "reason"))
            self.assertTrue(self.dispatch(key, self.claim(key), "accepted"))
        with self.transaction() as db:
            self.assertEqual(db.execute("SELECT count(*) FROM recovery").fetchone()[0], len(TARGETS))

    def test_unknown_acceptance_requires_exact_attempt(self):
        for kind in TARGETS:
            key = self.handoff(kind)
            generation = self.claim(key)
            with self.assertRaises(Interrupted):
                self.dispatch(key, generation, "lost_response")
            attempt = self.calls[-1]
            with self.transaction() as db:
                sql = """UPDATE intent SET state='accepted', receipt=?
                         WHERE key=? AND state='unknown' AND attempt=?"""
                self.assertEqual(db.execute(sql, ("receipt", key, "other")).rowcount, 0)
                self.assertEqual(db.execute(sql, ("receipt", key, attempt)).rowcount, 1)
                self.assertEqual(db.execute(sql, ("duplicate", key, attempt)).rowcount, 0)
            self.assertIsNone(self.claim(key))
            self.assertEqual(self.read(key)["receipt"], "receipt")
        self.assertEqual(len(self.calls), len(TARGETS))

    def test_expiry_and_distinct_target_instances(self):
        keys = [self.handoff(kind) for kind in TARGETS]
        self.assertEqual(len(set(keys)), len(TARGETS))
        review = self.handoff("review", target=("request-a", "community", "snapshot-a"))
        self.assertNotEqual(review, self.handoff("review"))
        self.now = 100
        for key in keys:
            self.assertIsNone(self.claim(key))
            self.assertEqual(self.read(key)["state"], "expired")
        self.assertEqual(self.calls, [])

    def test_frozen_email_is_not_split_after_revocation(self):
        original = TARGETS["email"] + ("item-a", "item-b")
        self.current["email"] = original
        key = self.handoff("email", target=original)
        with self.assertRaises(Interrupted):
            self.dispatch(key, self.claim(key), "lost_response")
        self.current["email"] = original[:-1]
        self.assertIsNone(self.claim(key))
        self.assertFalse(self.recover(key, 1, "authorized", "partial revocation"))
        self.assertEqual(self.read(key)["state"], "unknown")
        self.assertEqual(json.loads(self.read(key)["target"]), list(original))
        self.assertEqual(len(self.calls), 1)

    def test_retry_after_and_sibling_independence(self):
        press = self.handoff("press_child")
        cdn = self.handoff("cdn")
        self.dispatch(press, self.claim(press), "retry_after")
        self.dispatch(cdn, self.claim(cdn), "accepted")
        self.now += 6
        self.assertIsNone(self.claim(press))
        self.now += 1
        self.dispatch(press, self.claim(press), "accepted")
        self.assertIsNone(self.claim(cdn))
        self.assertEqual(len(self.calls), 3)


if __name__ == "__main__":
    unittest.main(verbosity=2)
