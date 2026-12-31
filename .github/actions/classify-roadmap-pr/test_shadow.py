import unittest
from shadow import assess
from test_classify import RoadmapClassification


class ReuseShadow(RoadmapClassification):
    def request(self):
        self.write('code.js', 'mixed original PR')
        self.commit()
        previous = self.git('rev-parse', 'HEAD').decode().strip()
        self.write('docs/architecture/roadmap/new.md', 'append docs')
        self.commit()
        return {'base': self.base, 'previous': previous,
                'head': self.git('rev-parse', 'HEAD').decode().strip(),
                'required_checks': ['Build community', 'Frontend Vitest result'],
                'repository': 'example/repo', 'pull_request': 1,
                'receipts': [{'check': check, 'head': previous, 'base': self.base,
                              'conclusion': 'success', 'event': 'pull_request',
                              'repository': 'example/repo', 'pull_request': 1,
                              'run_id': '123'} for check in ['Build community', 'Frontend Vitest result']]}

    def test_docs_append_shadow_only(self):
        result = assess(self.request(), self.git)
        self.assertTrue(result['candidate'])
        self.assertFalse(result['authorizes_skip'])

    def test_missing_success_or_wrong_identity(self):
        request = self.request()
        for key, value in [('conclusion', 'failure'), ('base', 'different'), ('head', 'different'),
                           ('event', 'push'), ('repository', 'other/repo'), ('pull_request', 2), ('run_id', '')]:
            with self.subTest(key=key):
                old = request['receipts'][0][key]
                request['receipts'][0][key] = value
                self.assertFalse(assess(request, self.git)['candidate'])
                request['receipts'][0][key] = old
        request['receipts'].pop()
        self.assertFalse(assess(request, self.git)['candidate'])

    def test_code_append_runs_full(self):
        request = self.request()
        self.write('code.js', 'changed again')
        self.commit()
        request['head'] = self.git('rev-parse', 'HEAD').decode().strip()
        self.assertFalse(assess(request, self.git)['candidate'])

    def test_malformed_evidence(self):
        self.assertFalse(assess({}, self.git)['candidate'])


def load_tests(loader, tests, pattern):
    return unittest.TestSuite(ReuseShadow(name) for name in ReuseShadow.__dict__ if name.startswith('test_'))


if __name__ == '__main__':
    unittest.main()
