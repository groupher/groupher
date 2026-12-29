"""Read-only verification of the frozen twelve-window matrix."""
import datetime
import hashlib
import importlib.util
import json
import statistics
from pathlib import Path

root = Path(__file__).resolve().parents[4]
matrix = root / '.playwright/interaction-a0/core-architecture/round2-20261220-01'
doc = root / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/core-architecture'
digest = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
state = json.loads((matrix/'state.json').read_text())
contract = json.loads((matrix/'contract.json').read_text())
assert state['status'] == 'complete' and len(state['windows']) == 12
assert len({r['label'] for r in state['windows']}) == 12
assert digest(doc.parent/'evidence/decision-budget-v1.json') == contract['budget']
spec = importlib.util.spec_from_file_location('frozen_summary', root/'scripts/experiments/interaction-a0/core-architecture/summarize.py')
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
rows = []
for plan, entry in zip(contract['windows'], state['windows']):
    assert all(entry[k] == v for k,v in plan.items())
    assert entry['formal_started'] and entry['status'] == 'recorded'
    d = Path(entry['directory'])
    v = contract['sources'][entry['group']]
    m = json.loads((d/'manifest.json').read_text())
    assert (m['sha'], m['database'], m['root']) == (v['sha'], v['database'], v['root'])
    assert m['args']['label'] == entry['label'] and m['args']['case'] == entry['case']
    assert all(m['args'][k] == contract['parameters'][k] for k in ['requests','window_ms','concurrency','checkout','fixture','cost'])
    assert m['pool_sizes'] == {'foreground':20,'background':2,'oban_notifier_connections':1}
    assert m['environment']['INTERACTION_LOAD_WARMUP_REQUESTS'] == '64'
    assert m['environment']['D12_OUTER_CHECKOUT'] == '0' and (d/'report.ndjson.started').exists()
    for f,h in m['experiment_sources'].items():
        assert digest(d/(h+'-'+Path(f).name)) == h
        if f in v['files']:
            assert v['files'][f] == h
    for f,h in m['request_documents'].items():
        assert digest(d/f) == h == v['files']['.playwright/interaction-a0/graphql/'+f]
    for f,h in v['files'].items():
        assert digest(matrix/'source-snapshots'/entry['group']/f) == h
    r = json.loads((d/'report.ndjson').read_text().splitlines()[0])
    raw_path = d/'report.ndjson.attempts.ndjson'
    raw = json.loads(raw_path.read_text().splitlines()[0])
    assert raw['window_start_utc'] == r['window_start_utc']
    assert len(raw['attempts']) == len(r['attempts'])
    for original, reconciled in zip(raw['attempts'], r['attempts']):
        assert all(reconciled[k] == v for k,v in original.items())
    s = mod.summarize(entry)
    s['attempts_sha256'] = digest(raw_path)
    assert s['foreground_validation']['status'] == 'passed' and s['stats_validation'] == 'passed'
    assert not any(s[k] for k in ['errors','unresolved','timeouts','supply_exhausted'])
    assert round(sum(s['five_sec_changes_per_second'])*5) == s['changed_in_window']
    attempts = [a for a in r['attempts'] if isinstance(a.get('request_started_us'),int)]
    assert len(attempts) == s['sent'] == s['completed']
    for a in attempts:
        assert a['actual_change'] == 1 and a['receipt']['outcome'] == 'CHANGED'
        assert a['initial']['voted'] != a['final']['voted']
    if entry['group'] == 'A':
        assert s['async_events'] == s['changed_total'] == r['async_evidence']['dispatched']
        assert s['event_identity_valid'] and s['preview_valid']
        assert r['end_backlog']['pending_units'] == r['final_backlog']['pending_units'] == 0
        stamp = lambda x: datetime.datetime.fromisoformat(x.replace('Z','+00:00'))
        s['drain_upper_s'] = (stamp(r['end_backlog']['sampled_at'])-stamp(r['window_start_utc'])).total_seconds()-30
        assert 0 <= s['drain_upper_s'] <= 10
    else:
        assert s['background_drain_s'] is None and s['background_observed_s'] >= 60
        assert s['final_backlog']['pending_units'] > 0
    s['report_sha256'] = digest(d/'report.ndjson')
    s['manifest_sha256'] = digest(d/'manifest.json')
    s.pop('cost',None)
    rows.append(s)
pairs=[]; medians={}
for case in ['hotspot','distributed']:
    groups={g:[r for r in rows if r['case']==case and r['group']==g] for g in ['S','A']}
    medians[case]={g:{k:statistics.median(r[k] for r in rr) for k in ['throughput','p50_ms','p95_ms','p99_ms']} for g,rr in groups.items()}
    for a,s in zip(groups['A'],groups['S']):
        assert a['round']==s['round']
        ratios={k:a[k]/s[k] for k in ['throughput','p95_ms','p99_ms']}
        passed=ratios['throughput'] >= (1.10 if case=='hotspot' else .95) and ratios['p95_ms'] <= (.85 if case=='hotspot' else 1.10) and (case!='hotspot' or ratios['p99_ms']<=1)
        pairs.append(dict(case=case,round=a['round'],ratios=ratios,passed=passed))
    medians[case]['ratio']={k:medians[case]['A'][k]/medians[case]['S'][k] for k in medians[case]['S']}
result=dict(windows=rows,pairs=pairs,medians=medians,passed=all(p['passed'] for p in pairs) and medians['hotspot']['ratio']['throughput']>=1.2)
out=doc/'evidence/p1-offline-closeout.json'
out.write_text(json.dumps(result,indent=2)+'\n')
print(json.dumps(dict(pairs=pairs,medians=medians,passed=result['passed']),indent=2))
assert result['passed']
