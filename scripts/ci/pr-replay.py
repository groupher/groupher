#!/usr/bin/env python3
"""保留历史全部执行成本，回放统一入口的可实现依赖与新增轻量任务。"""
import argparse
import copy
import json
from pathlib import Path


def schedule(jobs, overhead=0, policy='fifo', slots=20):
    nodes = {str(j['id']): dict(j, id=str(j['id']), deps=[str(d) for d in j['deps']], dur=j['dur'] + overhead) for j in jobs}
    tails = {}
    def tail(key, path=()):
        if key in path: raise ValueError('cyclic DAG')
        if key not in tails:
            tails[key] = nodes[key]['dur'] + max([tail(k, path + (key,)) for k, j in nodes.items() if key in j['deps']] or [0])
        return tails[key]
    for key in nodes: tail(key)
    time, completed, active, rows = 0, {}, [], []
    pending = set(nodes)
    while pending or active:
        ready = [k for k in pending if all(d in completed for d in nodes[k]['deps'])]
        ready.sort(key=lambda k: (-tails[k] if policy == 'tail' else 0, nodes[k].get('order', 0), k))
        for key in ready:
            if len(active) >= slots: break
            group = nodes[key].get('group')
            limit = nodes[key].get('maxParallel')
            if group and limit and sum(nodes[k].get('group') == group for _, k in active) >= limit:
                continue
            pending.remove(key)
            end = time + nodes[key]['dur']
            active.append((end, key))
            rows.append({'id': key, 'name': nodes[key]['name'], 'ready': max([completed[d] for d in nodes[key]['deps']] or [0]), 'start': time, 'end': end, 'duration': nodes[key]['dur']})
        if not active: raise ValueError('missing dependency')
        time = min(t for t, _ in active)
        finished = [(t, k) for t, k in active if t == time]
        for end, key in finished: completed[key] = end
        active = [(t, k) for t, k in active if t != time]
    # 独立核对依赖和峰值并发，不把模拟策略当GitHub的承诺。
    by_id = {r['id']: r for r in rows}
    for r in rows:
        assert all(by_id[d]['end'] <= r['start'] for d in nodes[r['id']]['deps'])
        r['modeledQueueSeconds'] = r['start'] - r['ready']
    events = sorted([(r['start'], 1) for r in rows] + [(r['end'], -1) for r in rows])
    used, peak = 0, 0
    for _, delta in events:
        used += delta
        peak = max(peak, used)
    assert peak <= slots
    return {'wallSeconds': time, 'runnerSeconds': sum(r['duration'] for r in rows), 'peak': peak, 'jobs': rows}


def envelope(source, light):
    jobs = copy.deepcopy(source)
    old_ids = {str(j['id']) for j in jobs}
    for order, job in enumerate(jobs):
        job.update(order=order, group='')
        job['deps'] = [str(d) for d in job['deps'] if str(d) in old_ids]
        if job['wf'].endswith('/backend-tests.yml') and job['jid'] == 'validate':
            job['deps'] = [d for d in job['deps'] if not any(str(n['id']) == d and n['jid'] == 'setup' for n in source)]
        if not job['deps']: job['deps'] = ['trusted-plan']
        if job['wf'].endswith('/backend-tests.yml') and job['jid'] == 'test': job['deps'].append('backend-plan')
        if job['wf'].endswith('/e2e-scenarios.yml') and job['jid'] == 'scenarios': job['deps'].append('browser-history')
    def add(key, deps, duration=light):
        jobs.append({'id': key, 'name': key, 'deps': deps, 'dur': duration, 'order': -1})
    add('trusted-plan', [])
    add('backend-plan', ['trusted-plan'])
    add('browser-history', ['trusted-plan'])
    for key, workflow in [('backend-receipt', 'backend-tests'), ('isolated-e2e-receipt', 'e2e')]:
        add(key, [str(j['id']) for j in source if j['wf'].endswith('/'+workflow+'.yml')])
    add('independent-coverage', [str(j['id']) for j in jobs])
    for name in ['documentation', 'community', 'vitest', 'browser', 'performance']: add(name+'-protected-result', ['independent-coverage'], 3)
    return jobs


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('constraints')
    parser.add_argument('output')
    parser.add_argument('--light-seconds', type=float, default=8)
    args = parser.parse_args()
    rounds = json.loads(Path(args.constraints).read_text())
    if isinstance(rounds, dict) and isinstance(rounds.get('jobs'), list):
        simulations = {
            str(slots): {
                str(extra): {policy: schedule(rounds['jobs'], extra, policy, slots) for policy in ['fifo', 'tail']}
                for extra in [0, 2, 5]
            } for slots in [8, 12, 16, 20]
        }
        result = {
            'schema': 1, 'model': 'current-native-workflow-DAG', 'planId': rounds.get('planId'),
            'workflows': rounds.get('workflows'), 'native': rounds.get('native'),
            'limitations': rounds.get('limitations', []) + ['tail为离线优先级模拟，GitHub不保证全局顺序；模拟排队不是平台实测'],
            'simulations': simulations,
        }
        Path(args.output).write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n')
        print(json.dumps({slots: {overhead: {policy: {k: v[k] for k in ['wallSeconds', 'runnerSeconds', 'peak']} for policy, v in policies.items()} for overhead, policies in rows.items()} for slots, rows in simulations.items()}))
        return
    reports = []
    for row in rounds:
        native = row['jobs']
        model = envelope(native, args.light_seconds)
        simulations = {str(extra): {policy: schedule(model, extra, policy) for policy in ['fifo', 'tail']} for extra in [0, 2, 5]}
        reports.append({'round': row['round'], 'historicalNativeJobs': len(native), 'historicalRunnerSeconds': sum(j['dur'] for j in native), 'modeledJobs': len(model), 'simulations': simulations})
    result = {'schema': 1, 'model': 'unchanged-work-dependency-envelope', 'runnerSlots': 20, 'lightJobSeconds': args.light_seconds,
              'limitations': ['保留原345个任务成本，未将前端合并、构建复用或新分片的节省当成实测', 'GraphQL三能力及合并构建按旧执行总量包络，不推断未测阶段耗时', 'tail策略是模拟可行下界，GitHub不保证全局优先级；fifo也不是平台排程保证', '新增轻量job耗时与每job冷启动额外成本为显式假设', '新触发领域缺少同版历史耗时，未计入此345任务包络，不能作为最终新版CI总耗时预测'], 'rounds': reports}
    Path(args.output).write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n')
    print(json.dumps([{'round': r['round'], **{f'{p}+{h}': r['simulations'][str(h)][p]['wallSeconds'] for h in [0,5] for p in ['fifo','tail']}} for r in reports]))


if __name__ == '__main__': main()
