#!/bin/zsh
set -eu
SITE_ROOT="${0:A:h}"
exec /usr/bin/python3 "$SITE_ROOT/scripts/preview.py"
