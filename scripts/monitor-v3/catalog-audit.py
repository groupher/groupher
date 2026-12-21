#!/usr/bin/env python3
"""只读核对当前 worktree 的隔离数据库；仅输出计数和指纹。"""
import argparse
import json
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser()
parser.add_argument('--target', choices=['dev', 'test'], required=True)
parser.add_argument('--schema', choices=['observer', 'monitor'], required=True)
parser.add_argument('--output', required=True)
parser.add_argument('--baseline')
args = parser.parse_args()
allocation = json.loads((ROOT / 'local/dev-hub/config/database-target.json').read_text())
target = allocation['targets'][args.target]
assert target['hostname'] == '127.0.0.1' and target['port'] == 5432
assert target['database'].endswith('_' + allocation['worktreeId'] + '_' + args.target)
connection = ['psql', '-X', '-qAt', '-v', 'ON_ERROR_STOP=1', '-h', '127.0.0.1', '-p', '5432',
              '-U', os.environ.get('DB_USERNAME', 'postgres'), '-d', target['database']]
environment = dict(os.environ, PGPASSWORD=os.environ.get('DB_PASSWORD', 'postgres'))

def query(sql):
    result = subprocess.run(connection + ['-c', sql], env=environment, capture_output=True, text=True, check=True)
    return json.loads(result.stdout) if result.stdout.strip() else None

def identifier(value):
    return '"' + value.replace('"', '""') + '"'

baseline = json.loads(Path(args.baseline).read_text()) if args.baseline else None
schema = args.schema
result = query("SELECT json_build_object('database',current_database(),'user',current_user,"
               "'version',current_setting('server_version'),'marker',shobj_description(oid,'pg_database')) "
               "FROM pg_database WHERE datname=current_database()")
assert allocation['worktreeId'] in (result.pop('marker') or ''), 'Database ownership marker differs'
result['schema'] = schema
result['migrations'] = query('SELECT json_agg(version ORDER BY version) FROM schema_migrations')
tables = query(f"SELECT coalesce(json_agg(tablename ORDER BY tablename),'[]') FROM pg_tables WHERE schemaname='{schema}'")
result['tables'] = {}
for table in tables:
    original = {'log_events': 'diagnostic_events', 'log_read_audits': 'diagnostic_read_audits'}.get(table, table)
    key = table if not baseline else (original if original in baseline['tables'] else table)
    columns = query(f"SELECT json_agg(column_name ORDER BY ordinal_position) FROM information_schema.columns "
                    f"WHERE table_schema='{schema}' AND table_name='{table}'")
    compare_columns = baseline['tables'][key]['columns'] if baseline and key in baseline['tables'] else columns
    # V3 Logs request_id 是对既有 http_request_id 的明确字段改名，比较时保持原JSON键。
    column_sources = {column: ('request_id' if schema == 'monitor' and table == 'log_events'
                              and column == 'http_request_id' and 'request_id' in columns else column)
                      for column in compare_columns}
    assert set(column_sources.values()).issubset(columns)
    projected = [identifier(column_sources[column]) + (' AS ' + identifier(column) if column_sources[column] != column else '')
                 for column in compare_columns]
    # Historical V2 migration 20261217000100 intentionally renamed this source value.
    # Compare all original columns after reversing only that documented transformation.
    if baseline and key == 'findings' and 20261217000100 not in baseline['migrations']:
        projected = ["CASE WHEN source='logs' THEN 'community' ELSE source END AS source"
                     if column == 'source' else identifier(column) for column in compare_columns]
        result['historical_value_transform'] = 'findings.source: community -> logs (20261217000100)'
    projection = ','.join(projected)
    summary = query(f"SELECT json_build_object('count',count(*),'fingerprint',"
                    f"md5(coalesce(string_agg(md5(row_to_json(row)::text),'' ORDER BY md5(row_to_json(row)::text)),''))) "
                    f"FROM (SELECT {projection} FROM {identifier(schema)}.{identifier(table)}) row")
    result['tables'][key] = dict(summary, columns=compare_columns, actual_table=table)
    if baseline and key in baseline['tables']:
        assert summary['count'] == baseline['tables'][key]['count'], f'Row count differs: {table}'
        assert summary['fingerprint'] == baseline['tables'][key]['fingerprint'], f'Preserved columns differ: {table}'
if baseline:
    assert set(baseline['tables']).issubset(result['tables']), 'Baseline tables are missing from the selected schema'
result['objects'] = query(f"SELECT json_agg(json_build_object('name',c.relname,'type',c.relkind) ORDER BY c.relname) "
                          f"FROM pg_class c JOIN pg_namespace n ON c.relnamespace=n.oid WHERE n.nspname='{schema}'")
result['legacy_objects'] = query("SELECT json_agg(json_build_object('name',c.relname,'type',c.relkind)) "
                                "FROM pg_class c JOIN pg_namespace n ON c.relnamespace=n.oid "
                                "WHERE n.nspname='monitor' AND c.relname LIKE '%observer%'")
result['constraints'] = query(f"SELECT json_agg(json_build_object('name',c.conname,'definition',pg_get_constraintdef(c.oid)) ORDER BY c.conname) "
                              f"FROM pg_constraint c JOIN pg_namespace n ON c.connamespace=n.oid WHERE n.nspname='{schema}'")
result['namespace_acl'] = query(f"SELECT json_build_object('owner',pg_get_userbyid(nspowner),'acl',nspacl) FROM pg_namespace WHERE nspname='{schema}'")
result['table_acl_count'] = query(f"SELECT to_json(count(*)) FROM pg_class c JOIN pg_namespace n ON c.relnamespace=n.oid WHERE n.nspname='{schema}' AND c.relacl IS NOT NULL")
result['default_acl_count'] = query(f"SELECT to_json(count(*)) FROM pg_default_acl a JOIN pg_namespace n ON a.defaclnamespace=n.oid WHERE n.nspname='{schema}'")
result['functions'] = query(f"SELECT json_agg(json_build_object('name',p.proname,'legacy_reference',position('observer.' in pg_get_functiondef(p.oid))>0)) FROM pg_proc p JOIN pg_namespace n ON p.pronamespace=n.oid WHERE n.nspname='{schema}'")
result['views'] = query(f"SELECT json_agg(json_build_object('name',viewname,'legacy_reference',position('observer.' in definition)>0)) FROM pg_views WHERE schemaname='{schema}'")
result['search_path'] = query("SELECT to_json(current_setting('search_path'))")
output = Path(args.output)
output.parent.mkdir(parents=True, exist_ok=True)
output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
print(json.dumps({'target': args.target, 'tables': len(tables), 'baseline_preserved': bool(baseline), 'output': str(output)}))
