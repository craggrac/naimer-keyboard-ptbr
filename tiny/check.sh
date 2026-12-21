#!/usr/bin/env bash
# The public checks of the tiny decoder (no personal data): build, the Swift tests, and parity of tiny/*.swift with the
# numpy reference (py/ref.py) through both matrix branches (SIMD kernel; Accelerate via tests/AccelerateStub), with
# the weights expanded and left int8.
#   tiny/check.sh [MODEL.bin]        (default tiny/naimer.bin; PYTHON overrides the venv)
set -euo pipefail
cd "$(dirname "$0")"
MODEL=${1:-naimer.bin}
PY=${PYTHON:-$HOME/.cache/naimer-tiny/venv/bin/python}
./build.sh
./build.sh stub
if [ -d "$HOME/.local/share/swift/compat" ]; then
    export LD_LIBRARY_PATH="$HOME/.local/share/swift/compat${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
build/tinytests "$MODEL"
"$PY" py/parity.py "$MODEL"
"$PY" py/parity.py "$MODEL" --low-memory --n 60
"$PY" py/parity.py "$MODEL" --bench build/stub/tinybench --n 40
"$PY" py/parity.py "$MODEL" --bench build/stub/tinybench --low-memory --n 40
build/stub/tinytests "$MODEL"
echo "tiny/check.sh: all passed"
