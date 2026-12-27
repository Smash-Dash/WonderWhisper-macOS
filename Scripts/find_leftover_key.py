#!/usr/bin/env python3
"""Whether a key was left behind in files. Prints yes or no, never the key or where it is.

Usage: printf '%s\\n' "$KEY" | python3 Scripts/find_leftover_key.py PATH...

The key comes on standard input, so that it is in no process list. Result bundles of xcodebuild
are compressed, which grep does not see through, so compressed files are looked at unpacked too.
Exits 2 when a file could not be read or unpacked: then nobody knows, and the answer is not "no".
"""

import gzip
import shutil
import subprocess
import sys
from pathlib import Path

ZSTD_MAGIC = b"\x28\xb5\x2f\xfd"
GZIP_MAGIC = b"\x1f\x8b"


def unzstd(data: bytes) -> bytes:
    try:
        from compression import zstd  # Python 3.14
    except ImportError:
        tool = shutil.which("zstd")
        if not tool:
            raise RuntimeError("needs Python 3.14 or `brew install zstd`")
        return subprocess.run(
            [tool, "-dcq"], input=data, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True
        ).stdout
    return zstd.decompress(data)


def is_left_in(path: Path, needles: list) -> bool:
    data = path.read_bytes()
    views = [str(path).encode(), data]
    if data.startswith(ZSTD_MAGIC):
        views.append(unzstd(data))
    elif data.startswith(GZIP_MAGIC):
        views.append(gzip.decompress(data))
    return any(needle in view for needle in needles for view in views)


def main() -> int:
    key = sys.stdin.readline().strip()
    if len(key) < 16 or len(sys.argv) < 2:
        print("Needs a key on standard input and at least one path", file=sys.stderr)
        return 2
    # Its beginning as well: a log can cut a long value short.
    needles = [part.encode(code) for part in (key, key[:20]) for code in ("utf-8", "utf-16-le")]
    unreadable = 0
    for root in map(Path, sys.argv[1:]):
        if not root.exists():
            unreadable += 1
            continue
        for path in [root] if root.is_file() else root.rglob("*"):
            if not path.is_file():
                continue
            try:
                if is_left_in(path, needles):
                    print("yes")
                    return 0
            except Exception as error:  # Each kind of compression has errors of its own.
                unreadable += 1
                reason = error if isinstance(error, RuntimeError) else type(error).__name__
                print(f"Could not look into a file: {reason}", file=sys.stderr)
    if unreadable:
        return 2
    print("no")
    return 0


if __name__ == "__main__":
    sys.exit(main())
