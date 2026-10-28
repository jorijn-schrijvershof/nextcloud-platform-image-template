#!/bin/sh
set -eu

STATE_BIN="${NC_LIFECYCLE_STATE_BIN:-/usr/local/bin/nc-lifecycle-state.sh}"
INSTALL_BIN="${NC_INSTALL_BIN:-/usr/local/bin/nc-install.sh}"
UPGRADE_BIN="${NC_UPGRADE_ORCHESTRATOR_BIN:-/usr/local/bin/nc-orchestrate-upgrade.sh}"

set +e
STATE_OUTPUT="$("$STATE_BIN" 2>&1)"
STATE_RC=$?
set -e

echo "$STATE_OUTPUT"

case "$STATE_RC" in
  0)
    echo "installed database detected; delegating to upgrade orchestrator"
    exec "$UPGRADE_BIN"
    ;;
  10)
    echo "first install required; running maintenance:install"
    exec "$INSTALL_BIN"
    ;;
  12)
    echo "FATAL: lifecycle state check failed with database error" >&2
    exit 12
    ;;
  13)
    echo "FATAL: partial install detected; refusing to guess" >&2
    exit 13
    ;;
  *)
    echo "FATAL: lifecycle state check returned unexpected rc=$STATE_RC" >&2
    exit 1
    ;;
esac
