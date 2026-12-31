import importlib.util
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location('classify', Path(__file__).with_name('classify.py'))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class RoadmapClassification(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.git('init', '-q')
        self.git('config', 'user.email', 'ci@example.test')
        self.git('config', 'user.name', 'CI')
        self.write('docs/architecture/roadmap/existing.md', 'initial')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').decode().strip()

    def tearDown(self):
        self.temp.cleanup()

    def git(self, *args):
        return subprocess.check_output(['git', '-C', str(self.root), *args], stderr=subprocess.DEVNULL)

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def commit(self):
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')

    def classify(self, event='pull_request'):
        head = self.git('rev-parse', 'HEAD').decode().strip()
        return module.classify(event, {'pull_request': {'number': 1, 'state': 'open', 'base': {'sha': self.base}, 'head': {'sha': head}}}, self.git)

    def test_added_and_modified_markdown(self):
        self.write('docs/architecture/roadmap/new.md', 'new')
        self.write('docs/architecture/roadmap/existing.md', 'changed')
        self.commit()
        self.assertTrue(self.classify())
        for event in ['push', 'workflow_dispatch', 'merge_group', 'schedule', 'pull_request_target']:
            self.assertFalse(self.classify(event))

    def test_cumulative_mixed_pr(self):
        self.write('code.js', 'code')
        self.commit()
        self.write('docs/architecture/roadmap/existing.md', 'changed')
        self.commit()
        self.assertFalse(self.classify())

    def test_empty(self):
        self.assertFalse(self.classify())

    def test_delete(self):
        (self.root / 'docs/architecture/roadmap/existing.md').unlink()
        self.commit()
        self.assertFalse(self.classify())

    def test_rename(self):
        self.git('mv', 'docs/architecture/roadmap/existing.md', 'docs/architecture/roadmap/renamed.md')
        self.commit()
        self.assertFalse(self.classify())

    def test_executable(self):
        (self.root / 'docs/architecture/roadmap/existing.md').chmod(0o755)
        self.commit()
        self.assertFalse(self.classify())

    def test_symlink(self):
        os.symlink('existing.md', self.root / 'docs/architecture/roadmap/link.md')
        self.commit()
        self.assertFalse(self.classify())

    def test_non_markdown(self):
        self.write('docs/architecture/roadmap/a.txt', 'text')
        self.commit()
        self.assertFalse(self.classify())

    def test_shallow_complete_and_incomplete_history(self):
        self.write('docs/architecture/roadmap/new.md', 'new')
        self.commit()
        shallow = self.root / '.git/shallow'
        shallow.write_text(self.base + '\n')
        self.assertTrue(self.classify())
        shallow.write_text(self.git('rev-parse', 'HEAD').decode())
        with self.assertRaises(subprocess.CalledProcessError):
            self.classify()

    def test_multiple_merge_bases(self):
        self.write('docs/architecture/roadmap/new.md', 'new')
        self.commit()
        def ambiguous(*args):
            return (self.base + '\n' + self.base + '\n').encode() if args[0] == 'merge-base' else self.git(*args)
        head = self.git('rev-parse', 'HEAD').decode().strip()
        event = {'pull_request': {'number': 1, 'state': 'open', 'base': {'sha': self.base}, 'head': {'sha': head}}}
        self.assertFalse(module.classify('pull_request', event, ambiguous))

    def test_malformed_records_and_events(self):
        self.assertFalse(module.classify('pull_request', {}))
        self.write('docs/architecture/roadmap/new.md', 'new')
        self.commit()
        def broken(*args):
            return b'incomplete' if args[0] == 'diff' else self.git(*args)
        head = self.git('rev-parse', 'HEAD').decode().strip()
        event = {'pull_request': {'number': 1, 'state': 'open', 'base': {'sha': self.base}, 'head': {'sha': head}}}
        self.assertFalse(module.classify('pull_request', event, broken))


if __name__ == '__main__':
    unittest.main()
