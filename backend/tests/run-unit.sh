#!/bin/bash
# Run the Python unit tests without writing __pycache__ into the source tree
# (scripts/check_project.py rejects bytecode). -I ignores PYTHONDONTWRITEBYTECODE,
# so -B is passed as well.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
export PYTHONDONTWRITEBYTECODE=1
exec python3 -I -B -m unittest discover "$here" "$@"
