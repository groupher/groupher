"""Offline read-only summary of the one finite C2 capacity test log."""
import collections
import json
import re
import statistics
import sys
from pathlib import Path

source = Path(sys.argv[1])
text = source.read_text().split('C2 finite capacity: %{', 1)[1]
keys = ['transactions', 'sql_count', 'hold_lower_us', 'hold_upper_us',
        'query_us', 'queue_us', 'wall_us']
parts = re.split(r'^      index: (\d+),$', text, flags=re.M)
samples = []
for index in range(1, len(parts), 2):
    block = parts[index + 1]
    sample = {'index': int(parts[index]),
              'targets': int(re.search(r'^      targets: (\d+)', block, re.M).group(1))}
    for role in ['old', 'new']:
        record = re.search(r'^      ' + role + r': %\{\n(.*?)^      \},?$',
                           block, re.M | re.S).group(1)
        sample[role] = {key: int(re.search(r'^        ' + key + r': (\d+)', record, re.M).group(1))
                        for key in keys}
        classes = collections.defaultdict(lambda: {'count': 0, 'rows': 0})
        for count, statement in re.findall(r'rows: (nil|\d+),\s*sql: "((?:\\.|[^"\\])*)"', record):
            sql = statement.replace('\\"', '"')
            verb = sql.split()[0].upper()
            table = re.search(r'(?:FROM|INTO|UPDATE)\s+"([^"]+)"(?:\."([^"]+)")?', sql, re.I)
            name = (table.group(2) or table.group(1)) if table else '-'
            entry = classes[verb + ' ' + name]
            entry['count'] += 1
            entry['rows'] += int(count) if count != 'nil' else 0
        assert sum(entry['count'] for entry in classes.values()) == sample[role]['sql_count']
        sample[role]['classes'] = dict(classes)
    samples.append(sample)

assert [sample['targets'] for sample in samples] == [4] * 6 + [1]
full = samples[:6]
summary = {}
for role in ['old', 'new']:
    summary[role] = {'full': {},
                     'tail': {key: samples[-1][role][key] for key in keys},
                     'job': {key: sum(sample[role][key] for sample in samples) for key in keys}}
    for key in keys:
        values = [sample[role][key] for sample in full]
        summary[role]['full'][key] = {'mean': round(statistics.mean(values), 2),
                                      'sd': round(statistics.stdev(values), 2),
                                      'min': min(values), 'max': max(values)}
claims = {}
for role in ['old', 'new']:
    block = re.search(r'^  ' + role + r'_claim: %\{\n(.*?)^  \},?$', text, re.M | re.S).group(1)
    claims[role] = {key: int(re.search(r'^    ' + key + r': (\d+)', block, re.M).group(1))
                    for key in ['sql_count', 'query_us', 'queue_us', 'wall_us']}

# Historical P4.2 revision Distributed: Oban role totals (us) / 195 jobs.
oban_query = 538454 / 195
oban_queue = 2192413 / 195
other = 41 * .02344 + (112.124679 + 75.091494) / 300
job = summary['new']['job']
upper = job['hold_upper_us'] + claims['new']['wall_us'] - claims['new']['queue_us'] + oban_query
wall = job['wall_us'] + claims['new']['wall_us'] + oban_query + oban_queue
model = []
for rate in [61, 76, 102]:
    jobs = rate / 25
    model.append({'rate': rate, 'jobs_per_s': jobs, 'job_period_ms': 1000 / jobs,
                  'model_job_wall_ms': wall / 1000,
                  'connection_lower_proxy': job['hold_lower_us'] * jobs / 1e6,
                  'connection_upper_proxy': upper * jobs / 1e6,
                  'other_connections_assumption': other,
                  'remaining_connections': 2 - other - upper * jobs / 1e6})
print(json.dumps({'source': str(source), 'samples': samples, 'summary': summary,
                  'claim': claims, 'capacity_model': model}, indent=2))
