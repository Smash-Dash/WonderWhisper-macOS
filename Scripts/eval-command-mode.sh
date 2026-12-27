#!/usr/bin/env bash
set +axv
set -euo pipefail

# Runs the scripted Command Mode sessions against real models and compares block edits with
# writing the whole text: correctness, time to the first text, time until ready. Also replies to
# made-up conversations and notes, and real web lookups: whether the fact and a source arrive, and
# how long that takes. A lookup costs about one cent. Then memory: "always", "never" and
# "remember" as a request and as text, drafts that follow memories, and what is learnt after a
# paste, with the time and the price of that request. --memory-only runs just this part.
# --edits-only leaves out the comparison with writing the whole text.
# Costs money. Reads the key from the environment only (never Keychain, never printed).
#
# xcodebuild must not have the key: it writes the environment of the tests into the result bundle.
# The test takes it from a named pipe instead. At the end everything the run wrote is searched for
# the key; the run fails if it is there.
#
#   OPENROUTER_API_KEY=... ./Scripts/eval-command-mode.sh [--runs N] [--models a,b] [--out DIR]
#       [--search-mode auto|fast|instant] [--memory-only] [--edits-only]
#
# WW_CHECK_CI=1 and WW_CHECK_DERIVED_DATA mean the same as in Scripts/check.sh.

RUNS="3"
MODELS="moonshotai/kimi-k3.2-flash,openai/gpt-6.2-sol"
OUT_DIR="${TMPDIR:-/tmp}/ww-command-eval"
# How Exa searches; empty is what the app sends, its default.
SEARCH_MODE=""
MEMORY_ONLY=""
EDITS_ONLY=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --runs) RUNS="$2"; shift 2 ;;
    --models) MODELS="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --search-mode) SEARCH_MODE="$2"; shift 2 ;;
    --memory-only) MEMORY_ONLY="1"; shift ;;
    --edits-only) EDITS_ONLY="1"; shift ;;
    -h|--help)
      echo "Usage: $0 [--runs N] [--models MODEL,MODEL] [--out DIR] [--search-mode auto|fast|instant] [--memory-only] [--edits-only]"
      exit 0
      ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [[ -z "${OPENROUTER_API_KEY:-}" ]]; then
  echo "OPENROUTER_API_KEY is not set in the environment." >&2
  exit 2
fi

# From here on no process that is started has it in its environment. A KEY that was exported
# before would stay exported, so it goes first.
unset KEY
KEY="$OPENROUTER_API_KEY"
unset OPENROUTER_API_KEY TEST_RUNNER_OPENROUTER_API_KEY

cd "$(dirname "$0")/.."
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
STARTED="$OUT_DIR/.started"
touch "$STARTED"

export TEST_RUNNER_WW_COMMAND_EVAL="1"
export TEST_RUNNER_WW_COMMAND_EVAL_RUNS="$RUNS"
export TEST_RUNNER_WW_COMMAND_EVAL_MODELS="$MODELS"
export TEST_RUNNER_WW_COMMAND_EVAL_OUT="$OUT_DIR"
export TEST_RUNNER_WW_COMMAND_EVAL_SEARCH_MODE="$SEARCH_MODE"
export TEST_RUNNER_WW_COMMAND_EVAL_MEMORY_ONLY="$MEMORY_ONLY"
export TEST_RUNNER_WW_COMMAND_EVAL_EDITS_ONLY="$EDITS_ONLY"

# Only the user can open this folder. A pipe holds nothing on disk.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ww-command-eval-run.XXXXXX")"
PIPE="$WORK/key"
BUNDLE="$WORK/eval.xcresult"
cleanup() {
  # The writer below, when no test came to read.
  kill $(jobs -pr) 2>/dev/null || true
  rm -f "$PIPE"
  # Stays when the result bundle is still in it.
  rmdir "$WORK" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' HUP TERM
mkfifo -m 600 "$PIPE"
# Waits until the test opens the pipe. printf is part of the shell and in no process list.
(printf '%s\n' "$KEY" >"$PIPE") 2>/dev/null &
export TEST_RUNNER_WW_COMMAND_EVAL_KEY_PIPE="$PIPE"

BUILD_ARGS=()
[[ -z "${WW_CHECK_DERIVED_DATA:-}" ]] || BUILD_ARGS+=(-derivedDataPath "$WW_CHECK_DERIVED_DATA")
if [[ "${WW_CHECK_CI:-0}" == "1" ]]; then
  BUILD_ARGS+=(
    -skipMacroValidation CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
    ENABLE_HARDENED_RUNTIME=NO
  )
fi

echo "Running the Command Mode sessions (models: $MODELS, runs: $RUNS, out: $OUT_DIR)..."
status=0
xcodebuild \
  -project "WonderWhisper.xcodeproj" \
  -scheme "WonderWhisper" \
  -destination 'platform=macOS' \
  -skipPackagePluginValidation \
  -resultBundlePath "$BUNDLE" \
  -collect-test-diagnostics never \
  ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"} \
  test \
  -only-testing:WonderWhisperTests/CommandSessionEvalTests \
  >"$OUT_DIR/xcodebuild.log" 2>&1 || status=$?

# A report from an earlier run says nothing about this one.
if [[ "$OUT_DIR/report.md" -nt "$STARTED" ]]; then
  cat "$OUT_DIR/report.md"
else
  echo "No report was written; see $OUT_DIR/xcodebuild.log" >&2
fi

found="$(printf '%s\n' "$KEY" | python3 Scripts/find_leftover_key.py "$OUT_DIR" "$WORK")" \
  || found="unknown"
echo "key found: $found"
if [[ "$found" != "no" ]]; then
  echo "The key may be in $OUT_DIR or $WORK. Look there, delete it and replace the key." >&2
  exit 3
fi
[[ ! -e "$BUNDLE" ]] || trash "$BUNDLE" || echo "The result bundle is still in $WORK" >&2
exit "$status"
