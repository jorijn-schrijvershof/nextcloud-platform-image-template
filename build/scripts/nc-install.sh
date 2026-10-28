#!/bin/sh
set -eu

: "${NC_DB_HOST:?NC_DB_HOST must be set}"
: "${NC_DB_PORT:?NC_DB_PORT must be set}"
: "${NC_DB_NAME:?NC_DB_NAME must be set}"
: "${NC_DB_USER:?NC_DB_USER must be set}"
: "${NC_DB_PASSWORD:?NC_DB_PASSWORD must be set}"

read_required_file() {
  label="$1"
  path="$2"
  if [ ! -r "$path" ]; then
    printf '%s file is not readable: %s\n' "$label" "$path" >&2
    exit 1
  fi
  cat "$path"
}

NC_ADMIN_USER_FILE="${NC_ADMIN_USER_FILE:-/nc-secrets/admin/username}"
NC_ADMIN_PASSWORD_FILE="${NC_ADMIN_PASSWORD_FILE:-/nc-secrets/admin/password}"
NC_ADMIN_USER="$(read_required_file NC_ADMIN_USER "$NC_ADMIN_USER_FILE")"
NC_ADMIN_PASSWORD="$(read_required_file NC_ADMIN_PASSWORD "$NC_ADMIN_PASSWORD_FILE")"

if [ -w /var/www/html/config/config.php ]; then
  sed -i "s/'installed'[[:space:]]*=>[[:space:]]*true/'installed' => false/" /var/www/html/config/config.php
fi

php /var/www/html/occ maintenance:install \
  --no-interaction \
  --database=pgsql \
  --database-host="$NC_DB_HOST" \
  --database-port="$NC_DB_PORT" \
  --database-name="$NC_DB_NAME" \
  --database-user="$NC_DB_USER" \
  --database-pass="$NC_DB_PASSWORD" \
  --admin-user="$NC_ADMIN_USER" \
  --admin-pass="$NC_ADMIN_PASSWORD"

echo "Install complete."

php /var/www/html/occ db:add-missing-indices --no-interaction
php /var/www/html/occ db:add-missing-columns --no-interaction
php /var/www/html/occ db:add-missing-primary-keys --no-interaction
echo "Indices + columns + primary keys added."

if [ -n "${SERVERINFO_TOKEN:-}" ]; then
  php /var/www/html/occ config:app:set --no-interaction serverinfo token --value "$SERVERINFO_TOKEN"
  echo "Serverinfo token configured."
fi
