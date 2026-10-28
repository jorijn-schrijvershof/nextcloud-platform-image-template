<?php
/**
 * Pre-upgrade gate for the Nextcloud Helm chart.
 *
 * Decides what kind of upgrade work (if any) needs to happen before the
 * Helm manifest-apply phase. Read from the database side of the world,
 * not from config.php's `version` key — that key is re-rendered to the
 * IMAGE version at every pod start by the chart's render init container,
 * so it is structurally useless as a signal of the DB's installed version.
 *
 * Exit codes (consumed by build/scripts/nc-orchestrate-upgrade.sh):
 *   0  → nothing pending; the helm upgrade is a manifest-only change.
 *   1  → at least one app's info.xml > oc_appconfig.installed_version
 *        but no pending DB migrations anywhere. Light path:
 *        `occ upgrade` only, no scale-down.
 *   2  → pending migrations for core or some enabled app
 *        (`MigrationService::getMigrationsToExecute('latest')` non-empty).
 *        Full orchestration: scale-down, drain, direct occ upgrade.
 *   11 → bootstrap failure or `MigrationService` API signature mismatch
 *        (NC ever changes the constructor → we fail fast, not silently).
 *   12 → DB connection works at TCP level (pg_isready passed) but auth
 *        or query fails — distinct from rc=11 to keep the runbook clear.
 *
 * Diagnostic output goes to stdout; FATAL messages go to stderr. The
 * shell wrapper captures both.
 */

require_once '/var/www/html/lib/base.php';

try {
    $conn = \OC::$server->get(\OC\DB\Connection::class);
    $appManager = \OC::$server->get(\OCP\App\IAppManager::class);
} catch (\Throwable $e) {
    fwrite(STDERR, "FATAL: bootstrap failed: " . $e->getMessage() . "\n");
    exit(11);
}

// MigrationService API self-test: catch NC API drift fast, before we
// trust the gate's pending-migration counts. Verifies the constructor
// AND the two public methods we depend on (getAvailableVersions and
// getMigratedVersions).
try {
    $probe = new \OC\DB\MigrationService('core', $conn);
    if (!is_array($probe->getAvailableVersions())) {
        throw new \RuntimeException('getAvailableVersions did not return an array');
    }
    if (!is_array($probe->getMigratedVersions())) {
        throw new \RuntimeException('getMigratedVersions did not return an array');
    }
} catch (\Throwable $e) {
    fwrite(STDERR, "FATAL: MigrationService API mismatch: " . $e->getMessage() . "\n");
    exit(11);
}

// pg_isready (init container) only verifies the listener, not auth.
// One SELECT confirms the upgrade SA can actually talk to the DB.
try {
    $conn->executeQuery('SELECT 1')->fetchOne();
} catch (\Throwable $e) {
    fwrite(STDERR, "FATAL: DB auth/query failed: " . $e->getMessage() . "\n");
    exit(12);
}

$apps = $appManager->getInstalledApps();

// NC's MigrationService::getMigrationsToExecute() is private. We
// reproduce its logic using the public getAvailableVersions() and
// getMigratedVersions() — a set diff between filesystem migration
// files (`Version*.php` under each scope's Migration directory) and
// the executed-versions list in oc_migrations for that scope.
//
// Per-app scopes are additionally gated on isUpgradeRequired(): occ
// upgrade only invokes MigrationService::migrate() for apps where
// info.xml <version> != oc_appconfig.installed_version (see
// Updater::doAppUpgrade in nextcloud/server). Apps that ship a new
// Version*.php file in a point release without bumping info.xml
// version (e.g. circles, which pins <version>32.0.0</version> across
// the entire v32.x line) would otherwise produce a false positive
// here — the file is on disk, has no oc_migrations row, but occ
// upgrade will never run it. Core has no such gate: doCoreUpgrade
// runs migrate() unconditionally.
//
// Catch \Throwable narrowly per scope: ServiceUnavailableException
// (DBAL connectivity), RuntimeException (no Migration directory),
// or scope-construct failures. A genuine bug surfaces as $availableInternal
// errors below, which propagate up to the outer catch.
$pendingMigrations = [];
foreach (array_merge(['core'], $apps) as $scope) {
    if ($scope !== 'core' && !$appManager->isUpgradeRequired($scope)) {
        continue;
    }
    try {
        $svc = new \OC\DB\MigrationService($scope, $conn);
    } catch (\Throwable $e) {
        // Scope has no Migration directory (most apps) — MigrationService
        // throws on construction in that case. Expected; skip.
        continue;
    }
    $available = $svc->getAvailableVersions();
    $migrated  = $svc->getMigratedVersions();
    $pending   = array_values(array_diff($available, $migrated));
    if (count($pending) > 0) {
        $pendingMigrations[$scope] = count($pending);
    }
}

$versionBumps = [];
foreach ($apps as $app) {
    if ($appManager->isUpgradeRequired($app)) {
        $versionBumps[] = $app;
    }
}

if (!empty($pendingMigrations)) {
    foreach ($pendingMigrations as $scope => $n) {
        echo "$scope: $n pending migration(s)\n";
    }
    foreach ($versionBumps as $app) {
        echo "$app: info.xml version bump\n";
    }
    exit(2);
}
if (!empty($versionBumps)) {
    foreach ($versionBumps as $app) {
        echo "$app: info.xml version bump\n";
    }
    exit(1);
}
echo "Nothing pending.\n";
exit(0);
