"""核对实际工作流的有限并发和依赖约束，避免模拟暗增可用runner。"""
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('pr_replay', Path(__file__).with_name('pr-replay.py'))
replay = importlib.util.module_from_spec(spec)
spec.loader.exec_module(replay)


class SchedulingTest(unittest.TestCase):
    def test_domain_parallel_limit_frees_runner_for_long_preparation(self):
        jobs = [dict(id=f'q{i}', name=f'q{i}', deps=[], dur=10, order=i,
                     group='quality', maxParallel=2) for i in range(6)]
        jobs += [dict(id='compile', name='compile', deps=[], dur=25, order=6),
                 dict(id='browser', name='browser', deps=['compile'], dur=5, order=7)]
        result = replay.schedule(jobs, slots=3)
        rows = {r['id']: r for r in result['jobs']}
        self.assertEqual(rows['compile']['start'], 0)
        self.assertEqual(rows['browser']['start'], 25)
        self.assertEqual(result['wallSeconds'], 30)
        self.assertEqual(result['runnerSeconds'], 90)
        self.assertEqual(result['peak'], 3)
        self.assertEqual(rows['q4']['modeledQueueSeconds'], 20)

    def test_missing_dependency_fails_instead_of_silently_skipping_work(self):
        with self.assertRaises(ValueError):
            replay.schedule([dict(id='receipt', name='receipt', deps=['missing'], dur=1)])


if __name__ == '__main__':
    unittest.main()
