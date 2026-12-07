"""Lint final D1 column names after applying the Status migrations in memory."""

import sqlite3
from pathlib import Path


def main():
    migrations = Path(__file__).resolve().parents[1] / "ops/status/migrations"
    with sqlite3.connect(":memory:") as connection:
        for migration in sorted(migrations.glob("*.sql")):
            connection.executescript(migration.read_text())
        violations = connection.execute("""
            SELECT s.name, c.name
            FROM sqlite_schema AS s, pragma_table_xinfo(s.name) AS c
            WHERE s.type IN ('table', 'view') AND lower(c.name) LIKE '%kind%'
            ORDER BY s.name, c.name
        """).fetchall()
    if violations:
        raise SystemExit("Use type in D1 column names:\n" + "\n".join(
            f"{table}.{column}" for table, column in violations
        ))
    print("D1 column names passed.")


if __name__ == "__main__":
    main()
