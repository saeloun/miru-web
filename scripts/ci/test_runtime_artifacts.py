from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from validate_runtime_artifacts import validate_artifacts


class RuntimeArtifactTest(unittest.TestCase):
    def test_regular_files_and_rejected_metadata_before_any_content_read(self):
        names = ["rav1e-libs-0.8.1_p20261129-r0.apk", "miru-rav1e.rsa.pub",
                 "provenance.json", "qualification.json"]
        cases = [("regular", None, None), ("symlink", names[0], None),
                 ("directory", names[1], None), ("missing", names[2], None),
                 ("empty", names[3], 0), ("oversize", names[0], 16 * 1024 * 1024 + 1),
                 ("oversize", names[1], 16 * 1024 + 1),
                 ("oversize", names[2], 64 * 1024 + 1),
                 ("oversize", names[3], 64 * 1024 + 1),
                 ("extra", None, None), ("root_symlink", None, None)]
        for kind, name, size in cases:
            with self.subTest(kind=kind, name=name), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                directory = root / "artifacts"
                directory.mkdir()
                for filename in names:
                    (directory / filename).write_bytes(b"synthetic artifact")
                target = directory / name if name else None
                if kind in ("symlink", "directory", "missing"):
                    target.unlink()
                    if kind == "symlink":
                        canary = root / "canary"
                        canary.write_text("canary contents must never be read")
                        target.symlink_to(canary)
                    elif kind == "directory":
                        target.mkdir()
                elif kind in ("empty", "oversize"):
                    with target.open("wb") as stream:
                        stream.truncate(size)
                elif kind == "extra":
                    (directory / "unexpected").touch()
                elif kind == "root_symlink":
                    link = root / "linked-artifacts"
                    link.symlink_to(directory, target_is_directory=True)
                    directory = link
                with patch("builtins.open", side_effect=AssertionError("content read")), \
                     patch.object(Path, "open", side_effect=AssertionError("content read")):
                    if kind == "regular":
                        self.assertIsNone(validate_artifacts(directory))
                    else:
                        with self.assertRaises((OSError, ValueError)):
                            validate_artifacts(directory)

        workflow = (Path(__file__).resolve().parents[2] /
                    ".github/workflows/alpine-runtime-evaluation.yml").read_text()
        self.assertLess(workflow.index('docker cp "$cid:/out/$file"'),
                        workflow.index('python3 scripts/ci/validate_runtime_artifacts.py'))
        self.assertLess(workflow.index('python3 scripts/ci/validate_runtime_artifacts.py'),
                        workflow.index('sha256sum "$RUNNER_TEMP/rav1e-artifacts/"*'))


if __name__ == "__main__":
    unittest.main()
