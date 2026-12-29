#!/usr/bin/env bash
# Translate MathComp to Lean and check the result.
#   mathcomp/run.sh                all twelve packages
#   mathcomp/run.sh boot order     only these (and the packages they import)
# Interrupted, the same command goes on after the last finished part.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.elan/bin:$PATH"
W="${MATHCOMP_WORK:-$PWD/work}"
[ -f translator/.lake/build/lib/librocq2lean__pilot_Rocq2Lean.so ] || (cd translator && lake build Rocq2Lean Rocq2Lean:shared)
[ -f "$W/statement-only.txt" ] || python3 mathcomp/tools/prepare.py
python3 mathcomp/tools/translate.py "$@"
python3 mathcomp/tools/compare.py "$@"
