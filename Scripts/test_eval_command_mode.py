#!/usr/bin/env python3
"""Self-check for eval-command-mode.sh and find_leftover_key.py.

Run: python3 Scripts/test_eval_command_mode.py

A stand-in for xcodebuild writes down everything it can see and takes the key from the pipe, as
the test does. The real one writes the environment of the tests into the result bundle.
"""

import gzip
import os
import pty
import select
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).parent
# Made up, and put together here so that the secret scan has nothing to find.
KEY = "-".join(["made", "up", "key", "for", "the", "eval", "0123456789"])

XCODEBUILD = """#!/bin/bash
{ env; printf '%s\\n' "$@"; ps -Awwo args= 2>/dev/null; } > "$SEEN"
cat "$TEST_RUNNER_WW_COMMAND_EVAL_KEY_PIPE" > "$TAKEN"
while [[ $# -gt 0 ]]; do [[ "$1" != -resultBundlePath ]] || bundle="$2"; shift; done
mkdir "$bundle"
[[ -z "${LEAK:-}" ]] || gzip -c "$TAKEN" > "$bundle/data"
sleep 1.1
echo "# report" > "$TEST_RUNNER_WW_COMMAND_EVAL_OUT/report.md"
exit "${CODE:-0}"
"""


def find(*paths: Path) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(HERE / "find_leftover_key.py"), *map(str, paths)],
        input=KEY + "\n", capture_output=True, text=True,
    )


def check_search(work: Path) -> None:
    folder = work / "search"
    (folder / "deep").mkdir(parents=True)
    (folder / "deep" / "log").write_text("nothing here")
    assert find(folder).stdout == "no\n"

    # As in a result bundle: among other text, so that it is really compressed.
    text = "\n".join([f"PATH_{n}=/usr/local/share/{n * n}" for n in range(40)] + [KEY]).encode()
    planted = {
        "plain": f"a {KEY} b".encode(),
        "cut short": KEY[:20].encode(),
        "wide": KEY.encode("utf-16-le"),
        "gzip": gzip.compress(text),
    }
    if shutil.which("zstd"):
        planted["zstd"] = subprocess.run(
            ["zstd", "-cq"], input=text, capture_output=True, check=True
        ).stdout
        assert KEY.encode() not in planted["zstd"]
    for name, data in planted.items():
        file = folder / "deep" / "planted"
        file.write_bytes(data)
        result = find(folder)
        assert result.stdout == "yes\n", name
        assert KEY not in result.stdout + result.stderr
        file.unlink()
    assert find(folder).stdout == "no\n"

    # What cannot be looked into is not clean.
    (folder / "broken").write_bytes(b"\x1f\x8bbroken")
    result = find(folder)
    assert result.returncode == 2 and result.stdout == ""
    assert find(folder / "not there").returncode == 2


def run_eval(work: Path, name: str, key_stdin: bool = False, **extra: str) -> tuple:
    folder = work / name
    for part in ("bin", "bin-trash", "tmp"):
        (folder / part).mkdir(parents=True)
    tools = {
        "xcodebuild": XCODEBUILD,
        "trash": f"#!/bin/bash\nmv \"$1\" '{folder}/bin-trash/'\n",
    }
    for tool, text in tools.items():
        (folder / "bin" / tool).write_text(text)
        (folder / "bin" / tool).chmod(0o755)
    env = dict(
        os.environ, PATH=f"{folder / 'bin'}:{os.environ['PATH']}", TMPDIR=str(folder / "tmp"),
        OPENROUTER_API_KEY=KEY, KEY="mine", SEEN=str(folder / "seen"), TAKEN=str(folder / "taken"), **extra,
    )
    command = ["bash", str(HERE / "eval-command-mode.sh"), "--out", str(folder / "out")]
    if key_stdin:
        del env["OPENROUTER_API_KEY"]
        command.append("--key-stdin")
    result = subprocess.run(
        command, input=KEY + "\n" if key_stdin else "", env=env, capture_output=True, text=True,
        timeout=60,
    )
    assert KEY not in result.stdout + result.stderr
    assert (folder / "taken").read_text() == KEY + "\n", "the key did not come through the pipe"
    assert KEY not in (folder / "seen").read_text(errors="replace"), "xcodebuild could see the key"
    return result, folder


def check_terminal(work: Path) -> None:
    """A key typed or pasted into a terminal is not shown."""
    folder = work / "terminal"
    folder.mkdir()
    tool = folder / "xcodebuild"
    tool.write_text("#!/bin/bash\ncat \"$TEST_RUNNER_WW_COMMAND_EVAL_KEY_PIPE\" > \"$TAKEN\"\n")
    tool.chmod(0o755)
    main_end, terminal = pty.openpty()
    env = dict(os.environ, PATH=f"{folder}:{os.environ['PATH']}", TAKEN=str(folder / "taken"),
               TMPDIR=str(folder))
    process = subprocess.Popen(
        ["bash", str(HERE / "eval-command-mode.sh"), "--key-stdin", "--out", str(folder / "out")],
        env=env, stdin=terminal, stdout=terminal, stderr=terminal, start_new_session=True,
    )
    os.close(terminal)
    shown = b""
    typed = False
    while select.select([main_end], [], [], 60)[0]:
        try:
            data = os.read(main_end, 4096)
        except OSError:  # Linux: the other end is closed.
            break
        if not data:
            break
        shown += data
        if not typed and b"OpenRouter key: " in shown:
            typed = True
            os.write(main_end, KEY.encode() + b"\n")
    process.wait(timeout=60)
    os.close(main_end)
    assert typed and (folder / "taken").read_text() == KEY + "\n", shown
    assert KEY.encode() not in shown, "the typed key was shown"


def check_script(work: Path) -> None:
    result, folder = run_eval(work, "clean")
    assert result.returncode == 0, result.stderr
    assert "# report" in result.stdout and "key found: no" in result.stdout
    assert (folder / "bin-trash" / "eval.xcresult").is_dir()
    assert not list((folder / "tmp").iterdir()), "something was left in the temporary folder"

    result, _ = run_eval(work, "from standard input", key_stdin=True)
    assert result.returncode == 0 and "key found: no" in result.stdout, result.stderr
    # Nothing on standard input is no key, whatever the environment has.
    result = subprocess.run(
        ["bash", str(HERE / "eval-command-mode.sh"), "--key-stdin", "--out", str(work / "none")],
        env=dict(os.environ, OPENROUTER_API_KEY=KEY), input="", capture_output=True, text=True,
        timeout=60,
    )
    assert result.returncode == 2 and "No key" in result.stderr

    check_terminal(work)

    # Together they would run nothing and pass.
    result = subprocess.run(
        ["bash", str(HERE / "eval-command-mode.sh"), "--memory-only", "--instructions-only"],
        env=dict(os.environ, OPENROUTER_API_KEY=KEY), input="", capture_output=True, text=True,
        timeout=60,
    )
    assert result.returncode == 2 and "not both" in result.stderr

    result, folder = run_eval(work, "own folder", WW_CHECK_CI="1", WW_CHECK_DERIVED_DATA="/dd")
    seen = (folder / "seen").read_text(errors="replace")
    assert "-derivedDataPath\n/dd\n" in seen and "\nCODE_SIGN_IDENTITY=-\n" in seen

    result, _ = run_eval(work, "failed turns", CODE="65")
    assert result.returncode == 65 and "key found: no" in result.stdout

    # A bundle with the key stays where the message says, and not in the Bin.
    result, folder = run_eval(work, "leak", LEAK="1")
    assert result.returncode == 3 and "key found: yes" in result.stdout
    assert not list((folder / "bin-trash").iterdir())


def main() -> None:
    with tempfile.TemporaryDirectory() as work:
        check_search(Path(work))
        check_script(Path(work))
    print("eval-command-mode self-check passed")


if __name__ == "__main__":
    main()
