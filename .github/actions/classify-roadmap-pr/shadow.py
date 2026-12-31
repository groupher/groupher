"""离线复用观测；输出不能授权跳过任何 CI 检查，不接入工作流。"""
import json
import sys
from classify import classify, git


def assess(request, run=git):
    reasons = []
    try:
        base, head, previous = (request[key] for key in ('base', 'head', 'previous'))
        required = request['required_checks']
        receipts = request['receipts']
        if not required or len(set(required)) != len(required):
            reasons.append('invalid-required-checks')
        indexed = {receipt['check']: receipt for receipt in receipts}
        if len(indexed) != len(receipts):
            reasons.append('duplicate-receipts')
        for check in required:
            receipt = indexed.get(check, {})
            if any(receipt.get(key) != value for key, value in {
                'head': previous, 'base': base, 'conclusion': 'success',
                'event': 'pull_request', 'repository': request['repository'],
                'pull_request': request['pull_request'],
            }.items()) or not receipt.get('run_id'):
                reasons.append(f'incomplete-receipt:{check}')
        # 只观测从旧成功 head 到当前 head 的追加提交，不能跨分叉推测证据。
        if run('merge-base', '--all', previous, head).decode().strip() != previous:
            reasons.append('previous-head-not-ancestor')
        event = {'pull_request': {'number': request['pull_request'], 'state': 'open',
                                  'base': {'sha': previous}, 'head': {'sha': head}}}
        if not classify('pull_request', event, run):
            reasons.append('increment-is-not-roadmap-only')
        # 同一目标基线、同一 PR、完整成功检查仅为离线候选，仍需平台可信证据复核。
    except Exception as error:
        reasons.append(f'incomplete-input:{type(error).__name__}')
    return {'mode': 'shadow-only', 'authorizes_skip': False,
            'candidate': not reasons, 'reasons': reasons,
            'evidence_status': 'unverified-offline-input'}


if __name__ == '__main__':
    print(json.dumps(assess(json.load(sys.stdin)), ensure_ascii=False, indent=2))
