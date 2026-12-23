#!/usr/bin/env python3
"""Self-check for publish_homebrew_cask.sh. Run: python3 Scripts/test_publish_homebrew_cask.py

Runs the script against a fake `gh`, so nothing touches GitHub. Guards against publishing a cask
whose version and checksum do not describe the released DMG, which breaks `brew install`.
"""

import base64
import os
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
SCRIPT = SCRIPTS / "publish_homebrew_cask.sh"
TAG = "2026-12-22.1"
DIGEST = "ab" * 32
OLD_CASK = """cask "wonderwhisper" do
  version "2026-07-27.1"
  sha256 "{old}"

  url "https://example.invalid/#{{version}}/WonderWhisper-#{{version}}.dmg"
  # version "in a comment" stays put
end
""".format(old="0" * 64)

# Answers the calls the script makes and records any write in $FAKE/put.
FAKE_GH = """#!/usr/bin/env python3
import os, sys
from pathlib import Path
fake, args = Path(os.environ["FAKE"]), sys.argv[1:]
if "PUT" in args:
    (fake / "put").write_text("\\n".join(a for a in args if "=" in a))
elif any("/releases/tags/" in a for a in args):
    print((fake / "digest").read_text())
elif any("raw" in a for a in args):
    sys.stdout.write((fake / "cask").read_text())
elif ".sha" in args:
    print("blob123")
elif ".permissions.push" in args:
    print((fake / "push").read_text())
else:
    sys.exit(f"unexpected gh call: {args}")
"""


def run(*args: str, cask: str = OLD_CASK, digest: str = f"sha256:{DIGEST}", push: str = "true",
        base64_stub: str = ""):
    """Returns (exit code, stderr, fields written to GitHub or None)."""
    with tempfile.TemporaryDirectory() as tmp:
        fake = Path(tmp)
        for name, text in (("cask", cask), ("digest", digest), ("push", push)):
            (fake / name).write_text(text)
        gh = fake / "gh"
        gh.write_text(FAKE_GH)
        gh.chmod(0o755)
        if base64_stub:
            (fake / "base64").write_text(f"#!/bin/bash\n{base64_stub}\n")
            (fake / "base64").chmod(0o755)
        env = {**os.environ, "FAKE": tmp, "PATH": f"{tmp}:{os.environ['PATH']}"}
        result = subprocess.run(["bash", str(SCRIPT), *args], capture_output=True, text=True, env=env)
        put = fake / "put"
        fields = dict(l.split("=", 1) for l in put.read_text().splitlines()) if put.exists() else None
        return result.returncode, result.stderr, fields


def main() -> int:
    code, err, put = run(TAG)
    assert code == 0 and put, f"publish failed: {err}"
    new_cask = base64.b64decode(put["content"]).decode()
    expected = OLD_CASK.replace('version "2026-07-27.1"', f'version "{TAG}"').replace("0" * 64, DIGEST)
    assert new_cask == expected, f"only version and sha256 may change:\n{new_cask}"
    assert put["sha"] == "blob123" and put["message"] == f"wonderwhisper {TAG}"

    # Re-running a finished release must not add an empty commit.
    code, _, put = run(TAG, cask=new_cask)
    assert code == 0 and put is None, "an up-to-date cask was published again"

    # The same tag can be re-released with a new DMG, and .10 is newer than .9.
    code, _, put = run(TAG, cask=new_cask, digest=f"sha256:{'cd' * 32}")
    assert code == 0 and "cd" * 32 in base64.b64decode(put["content"]).decode()
    at = lambda version: OLD_CASK.replace('"2026-07-27.1"', f'"{version}"', 1)
    assert run("2026-12-22.10", cask=at("2026-12-22.9"))[2], ".10 was treated as older than .9"

    # Anything unexpected must stop loudly and leave the cask alone.
    for label, args, kwargs in (
        ("missing DMG", (TAG,), {"digest": ""}),
        ("missing digest", (TAG,), {"digest": "null"}),
        ("bad tag", ("latest",), {}),
        ("no tag", (), {}),
        ("reshaped cask", (TAG,), {"cask": OLD_CASK.replace("  sha256", "  sha256 arm:")}),
        ("older than the cask", (TAG,), {"cask": at("2026-12-23")}),
        ("older revision", ("2026-12-22.9",), {"cask": at("2026-12-22.10")}),
        ("encoding fails", (TAG,), {"base64_stub": "exit 1"}),
        ("encoding fails part-way", (TAG,), {"base64_stub": "printf abcd; exit 1"}),
        ("no tap access", ("--check-access",), {"push": "false"}),
    ):
        code, err, put = run(*args, **kwargs)
        assert code != 0 and put is None and ("ERROR" in err or "encoding" in label), f"{label}: not refused ({code}, {err})"
    assert run("--check-access")[0] == 0, "tap access check rejected a working login"

    # The step only helps if every release runs it, after the DMG is up.
    release = (SCRIPTS / "release.sh").read_text()
    publish = release.find('Scripts/publish_homebrew_cask.sh "$TAG"')
    assert publish > release.find("gh release create") > 0, "release.sh does not publish the cask"

    print("publish_homebrew_cask: all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
