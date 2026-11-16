#!/usr/bin/env bash
# Capability check: confirms this environment can write, execute, and report.
set -euo pipefail
echo "Mari capability check"
echo "cwd: $(pwd)"
echo "date: $(date)"
echo "swift: $(swift --version 2>/dev/null | head -1)"
echo "OK"
