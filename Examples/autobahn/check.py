# SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
# Copyright (c) 2026 The bare-swift Project Authors.

"""Fails unless every Autobahn case passed (RFC-0051 W5, RFC-0052 P3).

Usage: python3 check.py reports/batches/*.json
"""

import json
import sys

ACCEPTED = {"OK", "NON-STRICT", "INFORMATIONAL"}

index = {}
for path in sys.argv[1:]:
    with open(path) as f:
        for agent, cases in json.load(f).items():
            index.setdefault(agent, {}).update(cases)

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
