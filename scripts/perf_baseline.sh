#!/bin/sh
# Runs the opt-in performance baseline (issue #10) in a release build and prints a Markdown row.
# Usage: scripts/perf_baseline.sh [output.json]
set -eu
out="${1:-${TMPDIR:-/tmp}/gwydion-perf.json}"
rm -f "$out"
GWYDION_PERF=1 GWYDION_PERF_OUT="$out" swift test -c release --filter PerformanceBaselineTests 2>&1 | grep -E "PERF |Test run with|✘|error:" || true
[ -s "$out" ] || { echo "perf_baseline: no results written to $out" >&2; exit 1; }
echo "results: $out"
echo "machine: $(sysctl -n hw.model) · $(sysctl -n machdep.cpu.brand_string) · macOS $(sw_vers -productVersion) · $(sysctl -n hw.ncpu) cores"
cat "$out"
