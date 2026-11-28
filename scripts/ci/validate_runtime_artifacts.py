"""Check copied package artifacts without opening their contents or following links."""
from pathlib import Path
import stat
import sys


LIMITS = {
    "rav1e-libs-0.8.1_p20261129-r0.apk": 16 * 1024 * 1024,
    "miru-rav1e.rsa.pub": 16 * 1024,
    "provenance.json": 64 * 1024,
    "qualification.json": 64 * 1024,
}


def validate_artifacts(directory):
    if not stat.S_ISDIR(directory.lstat().st_mode):
        raise ValueError("Invalid runtime artifact directory")
    if {entry.name for entry in directory.iterdir()} != set(LIMITS):
        raise ValueError("Invalid runtime artifact set")
    for name, limit in LIMITS.items():
        metadata = (directory / name).lstat()
        if not stat.S_ISREG(metadata.st_mode) or not 0 < metadata.st_size <= limit:
            raise ValueError("Invalid runtime artifact metadata")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Expected the runtime artifact directory")
    try:
        validate_artifacts(Path(sys.argv[1]))
    except (OSError, ValueError):
        raise SystemExit("Runtime artifact validation failed") from None
