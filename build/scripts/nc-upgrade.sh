#!/bin/sh
# Inner upgrade script — invoked by nc-orchestrate-upgrade.sh from BOTH
# the full-orchestration path (tier 2) and the light path (tier 1).
#
# The outer orchestrator already decided we need to be here — we don't
# re-gate. `occ upgrade` itself is idempotent via MigrationService and
# is a fast no-op if nothing's actually pending.
#
# We do not run separate Nextcloud maintenance wrapper commands: `occ upgrade`
# aborts with "Maybe an upgrade is already in process" if maintenance state is
# already enabled at startup. It manages that state internally during schema
# work. Live-traffic gating happens at the orchestrator layer (tier 2 scales
# DB-touching pods to 0; tier 1 has no schema changes).

set -eu

echo "Running occ upgrade --no-interaction"
php occ upgrade --no-interaction

echo "Upgrade complete."
