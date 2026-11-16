#!/usr/bin/env bash
# Run the automated test suites.
# Live Venice inference tests run only when VENICE_API_KEY is set; otherwise they
# are skipped and reported as skipped (never silently passed).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

echo "==> MariCore unit + integration tests"
if [ -n "${VENICE_API_KEY:-}" ]; then
  echo "    VENICE_API_KEY present: enabling live inference tests (MARI_INTEGRATION=1)"
  (cd "$REPO_ROOT/Packages/MariCore" && MARI_INTEGRATION=1 swift test)
else
  echo "    No VENICE_API_KEY: live inference tests will be skipped"
  (cd "$REPO_ROOT/Packages/MariCore" && swift test)
fi

echo "==> Terminal PTY smoke tests"
(cd "$REPO_ROOT/Packages/TerminalSmoke" && swift test)

echo "==> All test suites finished."