"""仅确认完整、普通 PR 的 roadmap Markdown 差异；其余情况运行正式验证。"""
import json
import os
import re
import subprocess
from pathlib import Path


def git(*args):
    return subprocess.check_output(['git', *args], stderr=subprocess.DEVNULL)


def classify(event_name, event, run=git):
    if event_name != 'pull_request':
        return False
    pr = event.get('pull_request', {})
    if not isinstance(pr.get('number'), int) or pr.get('state') != 'open':
        return False
    base, head = pr.get('base', {}).get('sha', ''), pr.get('head', {}).get('sha', '')
    if not all(re.fullmatch(r'[0-9a-f]{40}', sha) for sha in (base, head)):
        return False
    if run('rev-parse', 'HEAD').decode().strip() != head:
        return False
    bases = run('merge-base', '--all', base, head).decode().splitlines()
    if len(bases) != 1 or not re.fullmatch(r'[0-9a-f]{40}', bases[0]):
        return False
    merge_base = bases[0]
    if run('rev-parse', '--is-shallow-repository').strip() == b'true':
        shallow = Path(run('rev-parse', '--path-format=absolute', '--git-path', 'shallow').decode().strip()).read_text().splitlines()
        relevant = run('rev-list', f'{merge_base}..{base}', f'{merge_base}..{head}').decode().splitlines()
        if set(shallow).intersection(relevant):
            return False
    records = run('diff', '--raw', '-z', '--no-abbrev', '--find-renames', merge_base, head, '--').split(b'\0')
    if records[-1] != b'' or len(records) < 3 or len(records) % 2 != 1:
        return False
    for metadata, path in zip(records[0:-1:2], records[1:-1:2]):
        match = re.fullmatch(rb':(\d{6}) (\d{6}) ([0-9a-f]{40}) ([0-9a-f]{40}) ([AM])', metadata)
        if not match:
            return False
        old_mode, new_mode, _, _, status = match.groups()
        if new_mode != b'100644' or old_mode != (b'000000' if status == b'A' else b'100644'):
            return False
        if not re.fullmatch(rb'docs/architecture/roadmap/(?:[A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+\.md', path):
            return False
        if any(part in (b'.', b'..') for part in path.split(b'/')):
            return False
    return True


def main():
    docs_only = False
    try:
        docs_only = os.environ.get('CLASSIFY_ENABLED', 'true') == 'true' and classify(os.environ.get('GITHUB_EVENT_NAME'), json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_text()))
    except Exception as error:
        print(f'无法完整确认文档范围，执行正式验证：{type(error).__name__}')
    value = str(docs_only).lower()
    with open(os.environ['GITHUB_OUTPUT'], 'a') as output:
        output.write(f'docs-only={value}\n')
    with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as summary:
        summary.write('Roadmap 文档快速路径：' + ('已确认累计差异仅含普通 Markdown 新增或修改。' if docs_only else '未命中，执行正式验证。') + '\n')


if __name__ == '__main__':
    main()
