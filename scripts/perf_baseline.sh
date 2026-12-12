#!/bin/sh
# Runs the opt-in performance baseline (issues #10 and #51) in a release build and prints the results.
# Each suite runs in its own `swift test` process, one after another, so suites never compete for the CPU.
# Usage: scripts/perf_baseline.sh [output.json]
set -eu
out="${1:-${TMPDIR:-/tmp}/gwydion-perf.json}"
rm -f "$out"
for suite in \
    'GwydionEditionsTests\.PerformanceBaselineTests' \
    'GwydionEditionsTests\.SmartFilterPerformanceBaselineTests' \
    'GwydionFeaturesTests\.ReloadPerformanceBaselineTests' \
    'GwydionNetworkingTests\.ImagePerformanceBaselineTests'
do
    GWYDION_PERF=1 GWYDION_PERF_OUT="$out" swift test -c release --filter "$suite" 2>&1 \
        | grep -E "PERF |Test run with|✘|error:" || true
done
[ -s "$out" ] || { echo "perf_baseline: no results written to $out" >&2; exit 1; }
echo "results: $out"
echo "machine: $(sysctl -n hw.model) · $(sysctl -n machdep.cpu.brand_string) · macOS $(sw_vers -productVersion) · $(sysctl -n hw.ncpu) cores"
cat "$out"
