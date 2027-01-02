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
    def check_cache(self, data, expected=b"trusted-font", missing=False, filename="fonts-example_1.2_all.deb",
                    version="1.2", index_version=None, architecture="all", index_architecture=None):
        with tempfile.TemporaryDirectory() as root:
            path = pathlib.Path(root) / filename
            path.write_bytes(data)
            def run(command, **kwargs):
                if command[0] == "dpkg-deb":
                    output = f"Package: fonts-example\nVersion: {version}\nArchitecture: {architecture}\n"
                elif missing:
                    raise subprocess.CalledProcessError(100, command)
                else:
                    output = (
                        f"Package: fonts-example\nVersion: {index_version or version}\n"
                        f"Architecture: {index_architecture or architecture}\n"
                        f"SHA256: {hashlib.sha256(expected).hexdigest()}\n"
                    )
                return subprocess.CompletedProcess(command, 0, output, "")
            with patch.object(sys, "argv", ["verify", root]), patch.object(archives.subprocess, "run", side_effect=run), contextlib.redirect_stdout(io.StringIO()) as output:
                archives.main()
            return path.exists(), output.getvalue()

    def test_keeps_matching_index_hash(self):
        exists, output = self.check_cache(b"trusted-font")
        self.assertTrue(exists)
        self.assertIn("kept=1 discarded=0", output)

    def test_accepts_only_apt_epoch_encoding_and_exact_version(self):
        info = {"version": "1:1.2", "filename": "fonts-example_1%3a1.2_all.deb"}
        self.assertTrue(self.check_cache(b"trusted-font", **info)[0])
        self.assertFalse(self.check_cache(b"trusted-font", index_version="2:1.2", **info)[0])
        self.assertFalse(self.check_cache(b"trusted-font", index_architecture="amd64", **info)[0])
        for name in ["fonts-example_1:1.2_all.deb", "fonts-example_1%3A1.2_all.deb",
                     "fonts-example_1%253a1.2_all.deb"]:
            self.assertFalse(self.check_cache(b"trusted-font", version="1:1.2", filename=name)[0])

    def test_rejects_same_size_damaged_archive(self):
        exists, output = self.check_cache(b"damaged-font")
        self.assertFalse(exists)
        self.assertIn("kept=0 discarded=1", output)
        self.assertIn("hash=1", output)

    def test_missing_official_index_uses_cold_install(self):
        exists, output = self.check_cache(b"trusted-font", missing=True)
        self.assertFalse(exists)
        self.assertIn("missing-index=1", output)

    def test_missing_version_or_architecture_is_not_a_hash_hit(self):
        for mismatch in [{"index_version": "2.0"}, {"index_architecture": "amd64"}]:
            exists, output = self.check_cache(b"trusted-font", **mismatch)
            self.assertFalse(exists)
            self.assertIn("missing-entry=1", output)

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
