#!/bin/bash
# Run the switchboard tests. Read-only: everything happens in temp dirs with
# stub browsers, so no desktop file is changed and nothing is launched.
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
exec python3 -B -m unittest discover -s "$HERE" -p 'test_*.py' "$@"
