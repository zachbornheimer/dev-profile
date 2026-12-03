#!/usr/bin/env bash
# Large trees must be checked from metadata, not one reader process per file.
set -euo pipefail
source "$(dirname "$0")/done-support.sh"
setup_clone metadata
python3 - "$repo" <<'PY'
import pathlib
import sys
root = pathlib.Path(sys.argv[1])
for index in range(3000):
    (root / f'file {index}').touch()
PY
(cd "$repo" && timeout 2 wt done-check-tree) || fail 'metadata scan exceeded two seconds'
printf 'metadata fixture ok\n'
