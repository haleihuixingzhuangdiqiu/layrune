#!/bin/zsh
# One canonical Layrune entry; preserves the legacy bundle identity and all user data.
set -eu
SCRIPT_DIR="${0:A:h}"
TASK_DIR="${SCRIPT_DIR:h:h}"
exec /usr/bin/python3 "$SCRIPT_DIR/scripts/install-canonical.py" \
    --archive "${SCRIPT_DIR:h}/Layrune-0.1.0-arm64.zip" \
    --applications-dir "/Applications" \
    --backup-dir "$TASK_DIR/work/retired-apps.noindex"
