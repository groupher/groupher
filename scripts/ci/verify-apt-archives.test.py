import contextlib
import hashlib
import importlib.util
import io
import pathlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True

spec = importlib.util.spec_from_file_location("archives", pathlib.Path(__file__).with_name("verify-apt-archives.py"))
archives = importlib.util.module_from_spec(spec)
spec.loader.exec_module(archives)


class ArchivesTest(unittest.TestCase):
    def check_cache(self, data, expected=b"trusted-font", missing=False, filename="fonts-example_1.2_all.deb"):
        with tempfile.TemporaryDirectory() as root:
            path = pathlib.Path(root) / filename
            path.write_bytes(data)
            def run(command, **kwargs):
                if command[0] == "dpkg-deb":
                    output = "Package: fonts-example\nVersion: 1.2\nArchitecture: all\n"
                elif missing:
                    raise subprocess.CalledProcessError(100, command)
                else:
                    output = "Package: fonts-example\nVersion: 1.2\nArchitecture: all\nSHA256: " + hashlib.sha256(expected).hexdigest() + "\n"
                return subprocess.CompletedProcess(command, 0, output, "")
            with patch.object(sys, "argv", ["verify", root]), patch.object(archives.subprocess, "run", side_effect=run), contextlib.redirect_stdout(io.StringIO()) as output:
                archives.main()
            return path.exists(), output.getvalue()

    def test_keeps_matching_index_hash(self):
        exists, output = self.check_cache(b"trusted-font")
        self.assertTrue(exists)
        self.assertIn("kept=1 discarded=0", output)

    def test_rejects_same_size_damaged_archive(self):
        exists, output = self.check_cache(b"damaged-font")
        self.assertFalse(exists)
        self.assertIn("kept=0 discarded=1", output)

    def test_missing_official_index_uses_cold_install(self):
        exists, _ = self.check_cache(b"trusted-font", missing=True)
        self.assertFalse(exists)

    def test_rejects_valid_package_with_a_different_archive_name(self):
        exists, _ = self.check_cache(b"trusted-font", filename="another-package_1.2_all.deb")
        self.assertFalse(exists)

    def test_does_not_follow_archive_symlinks(self):
        with tempfile.TemporaryDirectory() as root:
            target = pathlib.Path(root) / "original"
            target.write_bytes(b"preserved")
            (pathlib.Path(root) / "fonts-example_1.2_all.deb").symlink_to(target)
            with patch.object(sys, "argv", ["verify", root]):
                with self.assertRaises(ValueError):
                    archives.main()
            self.assertEqual(target.read_bytes(), b"preserved")


if __name__ == "__main__":
    unittest.main()
