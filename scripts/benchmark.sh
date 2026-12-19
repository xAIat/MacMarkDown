#!/bin/bash
# MacMarkDown - Performance Benchmark Runner
# Usage: ./scripts/benchmark.sh
# Runs only PerformanceTests and prints the measured clock times.

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA="$PROJECT_DIR/.derived"
LOG="$DERIVED_DATA/benchmark.log"

echo "============================================"
echo "  MacMarkDown - Performance Benchmarks"
echo "============================================"

cd "$PROJECT_DIR"
mkdir -p "$DERIVED_DATA"

SIGN_ARGS=()
if [ -n "${DEVELOPMENT_TEAM:-}" ]; then
    SIGN_ARGS+=("DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM")
else
    SIGN_ARGS+=("CODE_SIGNING_ALLOWED=NO" "CODE_SIGN_IDENTITY=" "CODE_SIGNING_REQUIRED=NO")
fi

echo ""
echo "[1/2] Running PerformanceTests..."
if xcodebuild -project MacMarkDown.xcodeproj -scheme MacMarkDown \
    -derivedDataPath "$DERIVED_DATA" -destination 'platform=macOS' \
    ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} \
    -only-testing:MacMarkDownTests/PerformanceTests test > "$LOG" 2>&1; then
    grep -E "Test Case '.*' measured|Executed [0-9]+ tests" "$LOG" | tail -40
    echo "  Benchmarks completed"
else
    echo "  BENCHMARK FAILED:"
    grep -E "error:|failed|measured" "$LOG" | head -40 || true
    exit 1
fi

echo ""
echo "[2/2] Benchmark summary..."
grep -E "Test Case '.*' measured" "$LOG" || true
echo ""
echo "Full log: $LOG"
echo "============================================"
echo "  BENCHMARK RUN COMPLETE"
echo "============================================"
