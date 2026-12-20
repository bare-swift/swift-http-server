#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
# Copyright (c) 2026 The bare-swift Project Authors.
#
# Runs the Autobahn fuzzingclient against ws://127.0.0.1:9001 in batches and leaves one
# index per batch in reports/. wstest keeps every case's traffic in memory until it
# exits, and the compression cases (12, 13) send thousands of large messages, so one
# run over all cases needs more than 16 GB. A batch per case group keeps it small.
#
# Usage: autobahn/run.sh   (from Examples/, with Echo listening on port 9001)
set -euo pipefail
cd "$(dirname "$0")"
rm -rf reports
mkdir -p reports/batches
groups=("1.* 2.* 3.* 4.* 5.* 6.* 7.* 8.* 9.* 10.*")
for major in 12 13; do
  for minor in 1 2 3 4 5 6 7; do
    [ "$major" = 12 ] && [ "$minor" -gt 5 ] && continue
    groups+=("$major.$minor.*")
  done
done
for group in "${groups[@]}"; do
  cases=$(printf '"%s",' $group)
  name=$(echo "$group" | tr -c 'a-zA-Z0-9\n' '_' | cut -c1-40)
  cat > reports/spec.json <<SPEC
{
  "outdir": "./reports/servers",
  "servers": [{ "agent": "bare-swift", "url": "ws://127.0.0.1:9001" }],
  "cases": [${cases%,}],
  "exclude-cases": [],
  "exclude-agent-cases": {}
}
SPEC
  echo "== $group"
  start=$(date +%s)
  docker run --rm --net=host -v "$PWD/reports:/reports" -w / crossbario/autobahn-testsuite \
    wstest -m fuzzingclient -s /reports/spec.json > "reports/batches/$name.log" 2>&1
  cp reports/servers/index.json "reports/batches/$name.json"
  echo "   $(( $(date +%s) - start )) s"
done
