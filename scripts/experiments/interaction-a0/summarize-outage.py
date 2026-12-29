#!/usr/bin/env python3
"""记录一小时逻辑积压的通过或负面结果，不把超限排空时间填成零。"""
import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parents[3]
folder = root / '.playwright/interaction-a0'
label = 'outage-r2'
state = json.loads((folder / (label + '-controller.json')).read_text())
assert state['status'] in ['passed', 'negative_observation_recorded']
assert state.get('owned_fixture_cleanup') == 'public devhub test database reset completed'
raw = json.loads((folder / (label + '.json')).read_text())
result = {key: value for key, value in raw.items()
          if key not in ['baseline_reads_us', 'recovery_reads_us', 'final_consistency']}
result.update(status=state['status'], seed=70277, test_seconds=160.9,
              baseline_read_samples=len(raw['baseline_reads_us']),
              recovery_read_samples=len(raw['recovery_reads_us']),
              consistent_targets=sum(bool(row['consistent']) for row in raw['final_consistency']),
              checked_targets=len(raw['final_consistency']),
              oban_retry_count=None, oban_job_error_count=None,
              prior_attempt={'label': 'outage-r1', 'status': 'compile_failed_before_fixture',
                             'reason': 'user helper missing; repaired and no-start compile check passed before r2'},
              interpretation=[
                  '当前G4默认FIFO/50ms补扫/单角色唯一Job/后台池2，未在120秒内结清；原预算保持失败。',
                  '基线100读、恢复1853读，p95比率仅为该样本观察。基线抖动明显且未单独声明读预热，不外推稳定改善。',
                  'after计数在观察结束及停scanner后读取；已执行Job仍可完成，不能把后验计数冒充精确120秒水位或互动吞吐。',
                  '73个真实变化与719927个合成传输来源分列；不能按72万次有效变化算成本。',
                  '领域失败计数为0；Oban重试/错误未单独采集，保持null。',
                  '即使73目标Fact/Bitmap一致，也不等于全部事件待办已结清。',
              ])
artifacts = []
for name in [label + '.json', label + '.json.before.json', label + '.log', label + '-sources.json',
             label + '-controller.json', label + '-before-reset.log', label + '-after-reset.log',
             'outage-r1.log', 'outage-r1-sources.json', 'outage-r1-controller.json']:
    path = folder / name
    artifacts.append({'path': str(path.relative_to(root)), 'sha256': hashlib.sha256(path.read_bytes()).hexdigest()})
result['artifacts'] = artifacts
dest = root / 'docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence/outage-recovery-result.json'
dest.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
print(json.dumps({key: result[key] for key in ['status', 'observed_us', 'after', 'ordinary_read_p95_ratio']}, ensure_ascii=False))
