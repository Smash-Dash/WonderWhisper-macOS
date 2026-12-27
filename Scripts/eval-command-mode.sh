#!/usr/bin/env bash
set -euo pipefail

# Runs the scripted Command Mode sessions against real models and compares block edits with
# writing the whole text: correctness, time to the first text, time until ready. Also replies to
# made-up conversations and notes, and real web lookups: whether the fact and a source arrive, and
# how long that takes. A lookup costs about one cent. Then memory: "always", "never" and
# "remember" as a request and as text, drafts that follow memories, and what is learnt after a
# paste, with the time and the price of that request. --memory-only runs just this part.
# Costs money. Reads the key from the environment only (never Keychain, never printed).
#
#   OPENROUTER_API_KEY=... ./Scripts/eval-command-mode.sh [--runs N] [--models a,b] [--out DIR]
#       [--search-mode auto|fast|instant] [--memory-only]

RUNS="3"
MODELS="moonshotai/kimi-k3.2-flash,openai/gpt-6.2-sol"
OUT_DIR="${TMPDIR:-/tmp}/ww-command-eval"
# How Exa searches; empty is what the app sends, its default.
SEARCH_MODE=""
MEMORY_ONLY=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --runs) RUNS="$2"; shift 2 ;;
    --models) MODELS="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    --search-mode) SEARCH_MODE="$2"; shift 2 ;;
    --memory-only) MEMORY_ONLY="1"; shift ;;
    -h|--help)
      echo "Usage: $0 [--runs N] [--models MODEL,MODEL] [--out DIR] [--search-mode auto|fast|instant] [--memory-only]"
      exit 0
      ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [[ -z "${OPENROUTER_API_KEY:-}" ]]; then
  echo "OPENROUTER_API_KEY is not set in the environment." >&2
  exit 2
fi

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
export TEST_RUNNER_OPENROUTER_API_KEY="$OPENROUTER_API_KEY"

echo "Running the Command Mode sessions (models: $MODELS, runs: $RUNS, out: $OUT_DIR)..."
status=0
xcodebuild \
  -project "WonderWhisper.xcodeproj" \
  -scheme "WonderWhisper" \
  -destination 'platform=macOS' \
  -skipPackagePluginValidation \
  test \
  -only-testing:WonderWhisperTests/CommandSessionEvalTests \
  >"$OUT_DIR/xcodebuild.log" 2>&1 || status=$?

# A report from an earlier run says nothing about this one.
if [[ "$OUT_DIR/report.md" -nt "$STARTED" ]]; then
  cat "$OUT_DIR/report.md"
else
  echo "No report was written; see $OUT_DIR/xcodebuild.log" >&2
fi
exit "$status"
