# SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
# Copyright (c) 2026 The bare-swift Project Authors.

"""Fails unless every Autobahn case passed (RFC-0051 W5).

Usage: python3 check.py reports/servers/index.json
"""

import json
import sys

ACCEPTED = {"OK", "NON-STRICT", "INFORMATIONAL"}

with open(sys.argv[1]) as f:
    index = json.load(f)

failed = []
counts = {}
for agent, cases in index.items():
    for case, result in sorted(cases.items()):
        counts[result["behavior"]] = counts.get(result["behavior"], 0) + 1
        if result["behavior"] not in ACCEPTED or result["behaviorClose"] not in ACCEPTED:
            failed.append(f"{agent} {case}: {result['behavior']} / close {result['behaviorClose']}")

total = sum(len(cases) for cases in index.values())
print(f"{total} cases: " + ", ".join(f"{k} {v}" for k, v in sorted(counts.items())))
for line in failed:
    print("FAILED", line)
sys.exit(1 if failed or total == 0 else 0)
