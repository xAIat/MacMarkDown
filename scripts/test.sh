#!/bin/bash
# MacMarkDown - Unit Test Runner
# Usage: ./scripts/test.sh [--coverage]

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA="$PROJECT_DIR/.derived"
LOG="$DERIVED_DATA/test.log"
COVERAGE=false

if [ "${1:-}" = "--coverage" ]; then
    COVERAGE=true
fi

echo "============================================"
echo "  MacMarkDown - Unit Test Runner"
echo "  Coverage: $COVERAGE"
echo "============================================"

cd "$PROJECT_DIR"
mkdir -p "$DERIVED_DATA"

# Signing: allow development-team signing when DEVELOPMENT_TEAM is provided;
# otherwise build and test unsigned so CI and fresh clones work out of the box.
SIGN_ARGS=()
if [ -n "${DEVELOPMENT_TEAM:-}" ]; then
    SIGN_ARGS+=("DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM")
else
    SIGN_ARGS+=("CODE_SIGNING_ALLOWED=NO" "CODE_SIGN_IDENTITY=" "CODE_SIGNING_REQUIRED=NO")
fi

EXTRA_ARGS=()
if [ "$COVERAGE" = true ]; then
    EXTRA_ARGS+=("-enableCodeCoverage" "YES" "-resultBundlePath" "$DERIVED_DATA/TestResults.xcresult")
    rm -rf "$DERIVED_DATA/TestResults.xcresult"
fi

echo ""
echo "[1/2] Running unit tests..."
if xcodebuild -project MacMarkDown.xcodeproj -scheme MacMarkDown \
    -derivedDataPath "$DERIVED_DATA" -destination 'platform=macOS' \
    ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} \
    ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} test > "$LOG" 2>&1; then
    grep -E "Test Suite '.*' (passed|failed)|Executed [0-9]+ tests" "$LOG" | tail -12
    echo "  Tests passed"
else
    echo "  TEST FAILED:"
    grep -E "error:|failed" "$LOG" | head -30 || true
    exit 1
fi

if [ "$COVERAGE" = true ]; then
    echo ""
    echo "[2/2] Generating coverage report..."
    xcrun xccov view --report --only-targets "$DERIVED_DATA/TestResults.xcresult" 2>&1 || true
else
    echo ""
    echo "[2/2] Test summary..."
    grep -E "Executed [0-9]+ tests" "$LOG" | tail -1
fi

echo ""
echo "============================================"
echo "  TEST RUN COMPLETE"
echo "============================================"
