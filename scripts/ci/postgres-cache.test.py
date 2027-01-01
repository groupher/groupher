import os
import subprocess
import tempfile
import unittest
from pathlib import Path


class PostgreSQLCache(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.output = self.root / "output"
        self.log = self.root / "calls"
        self.env = {
            **os.environ,
            "PATH": f"{self.root}:{os.environ['PATH']}",
            "RUNNER_TEMP": str(self.root),
            "GITHUB_ACTIONS": "true",
            "GITHUB_OUTPUT": str(self.output),
            "PG_CACHE_KEY": "test",
            "PG_CACHE_WRITE": "true",
        }
        docker = self.root / "docker"
        docker.write_text("""#!/usr/bin/env python3
import json,os,sys
from pathlib import Path
root = Path(os.environ['RUNNER_TEMP'])
args = sys.argv[1:]
with (root / 'calls').open('a') as log:
    print(' '.join(args), file=log)
digest = 'sha256:' + 'a' * 64
if args[:3] == ['buildx','imagetools','inspect']:
    if '--raw' in args:
        print(json.dumps({'manifests':[{'platform':{'os':'linux','architecture':'amd64'},'digest':digest}]}))
    else:
        print(json.dumps({'os':'linux','architecture':'amd64','rootfs':{'diff_ids':[digest]}}))
elif args[:2] == ['image','inspect']:
    print(json.dumps({'Id':digest,'Os':'linux','Architecture':os.getenv('ARCH','amd64'),
          'RootFS':{'Layers':[digest,'sha256:'+'b'*64]},'Config':{'Env':['PG_VERSION=15.20-1']}}))
elif args[:2] == ['image','save']:
    Path(args[3]).write_bytes(b'image')
elif args[0] == 'build' and os.getenv('FAIL'):
    sys.exit(17)
""")
        docker.chmod(0o755)
        subprocess.run(["python3", "scripts/ci/postgres-cache.py", "identity"], env=self.env, check=True)
        self.assertIn("key=linux-amd64-", self.output.read_text())

    def build(self, **env):
        self.log.unlink(missing_ok=True)
        return subprocess.run(["bash", "scripts/ci/postgres-image.sh", "pg"],
                              env={**self.env, **env}, capture_output=True, text=True)

    def test_verified_archive(self):
        self.assertEqual(self.build().returncode, 0)
        self.assertIn("postgres-cache-ready=true", self.output.read_text())
        self.assertEqual(self.build(PG_CACHE_HIT="true").returncode, 0)
        self.assertIn("image load", self.log.read_text())
        self.assertNotIn("build -t", self.log.read_text())

    def test_corrupt_archive_falls_back(self):
        self.assertEqual(self.build().returncode, 0)
        (self.root / "groupher-postgres/image.tar").write_bytes(b"corrupt")
        self.assertEqual(self.build(PG_CACHE_HIT="true").returncode, 0)
        self.assertNotIn("image load", self.log.read_text())
        self.assertIn("build -t", self.log.read_text())

    def test_early_invalid_archive_defers_build(self):
        self.assertEqual(self.build().returncode, 0)
        self.output.unlink()
        (self.root / "groupher-postgres/image.tar").write_bytes(b"corrupt")
        result = self.build(PG_CACHE_HIT="true", PG_CACHE_RESTORE_ONLY="true")
        self.assertEqual(result.returncode, 75)
        self.assertFalse(self.log.exists())
        self.assertFalse(self.output.exists())

    def test_wrong_platform_falls_back(self):
        self.assertEqual(self.build().returncode, 0)
        self.assertEqual(self.build(PG_CACHE_HIT="true", ARCH="arm64").returncode, 0)
        self.assertIn("build -t", self.log.read_text())

    def test_cold_build_failure_is_fatal(self):
        self.assertNotEqual(self.build(FAIL="true").returncode, 0)
        self.assertNotIn("postgres-cache-ready", self.output.read_text())


if __name__ == "__main__":
    unittest.main()
