#!/bin/sh
set -eu

required_paths="
/usr/src/nextcloud
/var/www/html
/var/www/html/occ
/var/www/html/cron.php
/var/www/html/custom_apps
/usr/local/bin/nc-upgrade.sh
/usr/local/bin/nc-install.sh
/usr/local/bin/nc-lifecycle-state.sh
/usr/local/bin/nc-lifecycle.sh
/usr/local/bin/nc-orchestrate-upgrade.sh
/usr/local/lib/nc-upgrade-gate.php
/usr/local/bin/kubectl
/usr/local/bin/nc-notify-push
"

required_nonempty_paths="
/etc/ssl/certs/ca-certificates.crt
"

nextcloud_ca_bundle_paths="
/usr/src/nextcloud/resources/config/ca-bundle.crt
/var/www/html/resources/config/ca-bundle.crt
"

for path in $required_paths; do
  if [ ! -e "$path" ]; then
    echo "missing contract path: $path" >&2
    exit 1
  fi
done

for path in $required_nonempty_paths; do
  if [ ! -s "$path" ]; then
    echo "missing or empty contract path: $path" >&2
    exit 1
  fi
done

for path in $nextcloud_ca_bundle_paths; do
  if [ ! -s "$path" ] || [ -L "$path" ]; then
    echo "invalid shipped Nextcloud CA bundle path: $path" >&2
    exit 1
  fi
done

for tool in php sh rsync envsubst sed cp rm ls head kubectl pg_isready psql openssl update-ca-certificates; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "missing required tool: $tool" >&2
    exit 1
  fi
done

php -l /usr/local/lib/nc-upgrade-gate.php >/dev/null
php -r 'if (version_compare(phpversion("redis") ?: "0", "5.3.0", "<")) { fwrite(STDERR, "phpredis >= 5.3.0 required\n"); exit(1); }'
php -r '$path = "/etc/ssl/certs/ca-certificates.crt"; $data = @file_get_contents($path); if ($data === false || $data === "") { fwrite(STDERR, "PHP cannot read CA certificates bundle\n"); exit(1); }'
php -r 'require "/usr/src/nextcloud/version.php"; echo implode(".", $OC_Version), "\n";'

echo "image contract OK"
